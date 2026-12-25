## Step 1 of 3 in making inst/extdata/aedes_aedesSym2_tps.rds: downloads the
## inputs of aedes_mirror_fit.py that are too large to keep here.
##
## Rscript data-raw/aedes_mirror_fetch.R <download folder>
##
## Run from the package root. Fetches L2 dotprops for the root ids in
## data-raw/aedes_mirror/pairs.csv, about 3.5 million points, which takes about
## an hour and needs CAVE access to the aedes dataset. Finished chunks are
## skipped, so a stopped run can be restarted. Use one process only, since the
## python fetch is already multithreaded.
##
## Writes to the download folder
##   points-NNN.feather   root_id and x,y,z (microns), vx,vy,vz (unit tangents)
##   old_landmarks.csv    aedes and symmetric space landmarks (microns) of the
##                        previous registration, from the git history

library(aedes)

outdir <- commandArgs(TRUE)[1]
stopifnot(!is.na(outdir))
dir.create(outdir, showWarnings = FALSE, recursive = TRUE)

old_rds <- tempfile(fileext = ".rds")
status <- system2(
  "git",
  c("show", "ef3c49d:inst/extdata/aedes_aedesSym_1000_tps.rds"),
  stdout = old_rds
)
stopifnot(status == 0)
old <- readRDS(old_rds)
write.csv(cbind(old$refmat, old$tarmat), file.path(outdir, "old_landmarks.csv"),
          row.names = FALSE)

pairs <- read.csv("data-raw/aedes_mirror/pairs.csv", colClasses = "character")
ids <- c(pairs$root_id_L, pairs$root_id_R)
chunks <- split(ids, ceiling(seq_along(ids) / 100))

for (i in seq_along(chunks)) {
  f <- file.path(outdir, sprintf("points-%03d.feather", i))
  if (file.exists(f)) next
  nl <- with_aedes(fafbseg::read_l2dp(chunks[[i]], OmitFailures = TRUE))
  missing <- setdiff(chunks[[i]], names(nl))
  if (length(missing))
    stop("No L2 dotprops for: ", paste(missing, collapse = ", "))
  points <- lapply(chunks[[i]], function(id) {
    xyz <- nat::xyzmatrix(nl[[id]])
    vect <- nl[[id]]$vect
    data.frame(root_id = id, x = xyz[, 1], y = xyz[, 2], z = xyz[, 3],
               vx = vect[, 1], vy = vect[, 2], vz = vect[, 3])
  })
  # rename when complete, so that an interrupted write is not taken as finished
  arrow::write_feather(do.call(rbind, points), paste0(f, ".tmp"))
  file.rename(paste0(f, ".tmp"), f)
  message(format(Sys.time(), "%T "), "chunk ", i, " of ", length(chunks))
}
