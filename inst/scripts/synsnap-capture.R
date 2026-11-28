# Synapse capture curves for published Aedes synapse snapshots, for the QC
# dashboard. Run by synsnap-cron.sh (with SYNSNAP_CAPTURE=1) after each publish:
#
#   Rscript synsnap-capture.R
#
# with environment variables
#
#   SYNSNAP_ROOT  snapshot folder (as for synsnap-cron.sh)
#   SYNSNAP_DEST  publish folder; results go in its capture/ subfolder
#   SYNSNAP_CAPTURE_DAYS  how far back to fill in missing results (default 7)
#
# FlyTable access (FLYTABLE_TOKEN) is needed for body status.
#
# For each published snapshot from the last few days without results it writes
# capture/<tag>.parquet: the output of aedes_synapse_capture() for the whole
# brain (region "all") and for central brain vs optic lobe ("CB", "OL"),
# thinned to every 10th rank to the end of tier B then log spaced ranks (keeping
# the last body of each tier). capture/history.csv has aedes_capture_summary()
# for every snapshot and capture/index.json describes the latest results.
#
# Tiers: A = any FlyTable row for the body has a good status (GOOD below),
# B = other bodies in FlyTable, C = bodies not in FlyTable. A synapse is OL
# when its pre/post midpoint lies inside either OL mesh; the ids of OL
# synapses are cached in SYNSNAP_ROOT/derived for each static.parquet.
suppressMessages({
  library(aedes)
  library(dplyr)
})

CAPTURE_FORMAT <- 1L
NMAX <- 500000L
GOOD <- c("adequate", "SecondPass", "complete", "proofread")
TIERS <- c(A = "adequate/SecondPass/complete/proofread",
           B = "other FlyTable", C = "not in FlyTable")
MESH_SET <- "ol_meshes_2026_09_29"
MESH_URLS <- paste0("https://storage.googleapis.com/aedes_whole-brain/meshes/",
                    MESH_SET, "/", c("10000", "10001"))  # LHS, RHS; nm

root <- Sys.getenv("SYNSNAP_ROOT")
dest <- Sys.getenv("SYNSNAP_DEST")
if (!nzchar(root) || !nzchar(dest)) stop("Set SYNSNAP_ROOT and SYNSNAP_DEST")
days <- as.numeric(Sys.getenv("SYNSNAP_CAPTURE_DAYS", "7"))
outdir <- file.path(dest, "capture")
dir.create(outdir, showWarnings = FALSE)

# write via a temporary file so the published file is never half written
write_atomic <- function(x, path, fun) {
  tmp <- paste0(path, ".tmp")
  fun(x, tmp)
  if (!file.rename(tmp, path)) stop("Could not write ", path)
}

status_tiers <- function(meta) {
  tibble(root = bit64::as.integer64(meta$root_id),
         good = meta$status %in% GOOD) %>%
    filter(!is.na(.data$root), .data$root != 0) %>%
    group_by(.data$root) %>%
    summarise(tier = if_else(any(.data$good), "A", "B"), .groups = "drop") %>%
    mutate(tier = factor(.data$tier, levels = c("A", "B")))
}

# the ngmesh format is in nat after 1.11.1 (natverse/nat#530)
read_ngmesh <- function(u) {
  tryCatch(nat::read.neuron(u, format = "ngmesh"),
           error = function(e) malevnc:::read_neuroglancer_mesh(u))
}

# parquet file of the ids of OL synapses; positions only depend on
# static.parquet, identified by the checksum in static.json
ol_synapse_ids <- function(tag) {
  md5 <- jsonlite::fromJSON(file.path(root, "static.json"))$source_md5
  cache <- file.path(root, "derived", sprintf(
    "ol_ids_%s_%s.parquet", MESH_SET, gsub("[^A-Za-z0-9]", "", md5)))
  if (file.exists(cache)) return(cache)
  dir.create(dirname(cache), showWarnings = FALSE)
  ids <- aedes_synapses_in_mesh(
    lapply(MESH_URLS, read_ngmesh),
    aedes_synapse_data(details = TRUE, snapshot = tag, root = root))
  write_atomic(tibble(id = ids), cache, arrow::write_parquet)
  cache
}

# every 10th rank to the end of tier B, then log spaced; plus each tier's end
thin <- function(x) {
  x %>%
    group_by(.data$region) %>%
    filter({
      ends <- tapply(.data$rank, .data$tier, max)
      endb <- max(c(1, ends[c("A", "B")]), na.rm = TRUE)
      logr <- round(10^seq(log10(endb), log10(max(.data$rank)), length.out = 500))
      .data$rank %% 10 == 0 & .data$rank <= endb | .data$rank %in%
        c(1, ends, logr, 100000L, NMAX)
    }) %>%
    ungroup()
}

capture_tag <- function(tag, timestamp) {
  tiers <- status_tiers(aedes_meta(timestamp = timestamp))
  syn <- aedes_synapse_data(snapshot = tag, root = root) %>%
    select("id", "pre_root", "post_root")
  con <- dbplyr::remote_con(syn)
  olt <- tbl(con, sql(sprintf("SELECT id, TRUE AS ol FROM read_parquet('%s')",
                              ol_synapse_ids(tag))))
  nm <- basename(tempfile("capture_syn_"))
  on.exit(DBI::dbExecute(con, paste("DROP TABLE IF EXISTS", nm)))
  syn <- syn %>%
    left_join(olt, by = "id") %>%
    transmute(region = if_else(is.na(.data$ol), "CB", "OL"),
              pre_root = .data$pre_root, post_root = .data$post_root) %>%
    compute(name = nm)
  wb <- aedes_synapse_capture(syn, tiers, nmax = NMAX, rest = "C") %>%
    mutate(region = "all", .before = 1)
  reg <- aedes_synapse_capture(syn, tiers, by = "region", nmax = NMAX, rest = "C")
  thin(bind_rows(wb, reg))
}

man <- jsonlite::fromJSON(file.path(dest, "manifest.json"))
snaps <- man$snapshots[c("tag", "timestamp")]
snaps$time <- as.POSIXct(snaps$timestamp, tz = "UTC")
todo <- snaps[snaps$time > Sys.time() - days * 86400 &
                !file.exists(file.path(outdir, paste0(snaps$tag, ".parquet"))) &
                dir.exists(file.path(root, snaps$tag)), ]
todo <- todo[order(todo$time), ]

hfile <- file.path(outdir, "history.csv")
history <- if (file.exists(hfile))
  utils::read.csv(hfile, colClasses = "character", na.strings = "") else data.frame()
errors <- character()
for (i in seq_len(nrow(todo))) {
  tag <- todo$tag[i]
  message("capture for ", tag, " (", todo$timestamp[i], ")")
  res <- tryCatch(capture_tag(tag, todo$timestamp[i]), error = function(e) {
    errors[[tag]] <<- conditionMessage(e)
    message("  failed: ", conditionMessage(e))
    NULL
  })
  if (is.null(res)) next
  write_atomic(res, file.path(outdir, paste0(tag, ".parquet")), arrow::write_parquet)
  s <- aedes_capture_summary(res) %>%
    left_join(distinct(res, .data$region, .data$total), by = "region") %>%
    mutate(tag = tag, timestamp = todo$timestamp[i], .before = 1) %>%
    mutate(across(everything(), as.character))
  history <- bind_rows(history[history$tag != tag, , drop = FALSE], s)
}
if (nrow(todo) > length(errors))
  write_atomic(arrange(history, .data$timestamp, .data$region),
               hfile, function(x, f) utils::write.csv(x, f, row.names = FALSE, na = ""))

done <- snaps[file.exists(file.path(outdir, paste0(snaps$tag, ".parquet"))), ]
latest <- done[which.max(done$time), ]
write_atomic(list(
  format = CAPTURE_FORMAT,
  created = format(Sys.time(), tz = "UTC", usetz = TRUE),
  latest = if (nrow(latest)) latest$tag else NULL,
  latest_timestamp = if (nrow(latest)) latest$timestamp else NULL,
  ok = !length(errors),
  errors = as.list(errors),
  nmax = NMAX,
  regions = list(all = "whole brain", CB = "central brain",
                 OL = paste("pre/post midpoint inside", MESH_SET)),
  tiers = as.list(TIERS)
), file.path(outdir, "index.json"), function(x, f)
  jsonlite::write_json(x, f, auto_unbox = TRUE, pretty = TRUE, null = "null"))

if (length(errors)) stop("capture failed for ", paste(names(errors), collapse = ", "))
cat("capture:", if (nrow(todo)) todo$tag else "nothing to do", "\n")
