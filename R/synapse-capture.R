#' Cumulative synapse capture by ranked body
#'
#' @description `aedes_synapse_capture()` ranks bodies (root ids) and reports
#'   what fraction of all synapses is captured as more bodies are included:
#'   on the presynaptic side, the postsynaptic side and on both sides (a
#'   connection between two captured bodies).
#'
#'   `aedes_capture_summary()` picks out the capture at the last body of each
#'   tier and at given ranks.
#'
#' @details Bodies are ranked by tier (in the order of the levels of
#'   `tiers$tier` when it is a factor, otherwise sorted), with bodies not in
#'   `tiers` last, then by their number of synapses (pre plus post) within
#'   each tier. A connection is captured once both of its bodies are, i.e. at
#'   the larger of their two ranks. Synapses on root 0 (no body) are never
#'   captured but count in the totals, so fractions are of all synapses.
#'
#'   With `by`, bodies are ranked separately within each group, counting only
#'   the synapses in that group, and fractions are of the group's synapses.
#'   For example `by = "region"` with a column that labels each synapse by
#'   brain region gives one capture curve per region.
#'
#'   The work is done in the database behind `syn`, so it scales to the whole
#'   synapse table; only the `nmax` top ranked bodies per group are returned.
#'
#' @param syn A lazy table of synapses with columns `pre_root`, `post_root`
#'   and any `by` columns, such as from [aedes_synapse_data()].
#' @param tiers A data frame with columns `root` and `tier`, one row per root
#'   id, giving the tier of each body. `NULL` (the default) ranks bodies by
#'   synapse count alone.
#' @param by Names of columns of `syn` to compute capture separately for.
#' @param nmax The number of top ranked bodies to return per group.
#' @param rest The tier label for bodies not in `tiers`.
#' @return For `aedes_synapse_capture()`, a data frame with one row per ranked
#'   body per group: the `by` columns, `rank`, `root`, `tier` (a factor), `n`
#'   (the body's synapses), `total` (the group's synapses) and the cumulative
#'   fractions `frac_pre`, `frac_post` and `frac_both`.
#' @seealso [aedes_plot_capture()]
#' @export
#' @examples
#' \dontrun{
#' syn <- aedes_synapse_data()
#' good <- c("adequate", "SecondPass", "complete", "proofread")
#' meta <- aedes_meta(timestamp = aedes_use_snapshot(set = FALSE)$timestamp)
#' tiers <- data.frame(root = meta$root_id,
#'                     tier = ifelse(meta$status %in% good, "A", "B"))
#' # a root in both tiers counts as A
#' tiers <- tiers[order(tiers$tier), ]
#' tiers <- tiers[!duplicated(tiers$root), ]
#' cap <- aedes_synapse_capture(syn, tiers, rest = "C")
#' aedes_capture_summary(cap)
#' }
aedes_synapse_capture <- function(syn, tiers = NULL, by = NULL,
                                  nmax = 500000L, rest = "other") {
  if (!inherits(syn, "tbl_lazy"))
    stop("`syn` must be a lazy table, such as from aedes_synapse_data()",
         call. = FALSE)
  missing <- setdiff(c("pre_root", "post_root", by), colnames(syn))
  if (length(missing))
    stop("`syn` has no column(s) ", paste(missing, collapse = ", "), call. = FALSE)
  nmax <- as.integer(nmax)
  if (is.null(tiers)) tiers <- data.frame(root = bit64::integer64(), tier = character())
  if (!all(c("root", "tier") %in% colnames(tiers)))
    stop("`tiers` must have columns `root` and `tier`", call. = FALSE)
  levs <- if (is.factor(tiers$tier)) levels(tiers$tier)
  else sort(unique(as.character(tiers$tier)))
  if (rest %in% levs) stop("`rest` must not be one of the tiers", call. = FALSE)
  tiers <- data.frame(root = bit64::as.integer64(tiers$root),
                      tier_rank = match(as.character(tiers$tier), levs))
  if (anyNA(tiers$root) || anyNA(tiers$tier_rank))
    stop("`tiers` has missing root ids or tiers", call. = FALSE)
  if (anyDuplicated(tiers$root))
    stop("`tiers` must have one row per root id", call. = FALSE)
  rest_rank <- length(levs) + 1L

  con <- dbplyr::remote_con(syn)
  tt <- dplyr::tbl(con, synsnap_register(con, tiers))
  totals <- syn %>%
    dplyr::count(dplyr::across(dplyr::all_of(by)), name = "total") %>%
    dplyr::collect() %>%
    dplyr::mutate(total = as.numeric(.data$total))

  # synapses per body on each side; n_pre and n_post also give the pre and
  # post capture curves directly, since each ranked body has its own rank
  side <- function(col, pre)
    syn %>% dplyr::select(dplyr::all_of(by), root = !!col) %>%
    dplyr::mutate(pre = !!pre)
  ranks_nm <- synsnap_tmpname("capture_ranks_")
  on.exit(DBI::dbExecute(con, paste("DROP TABLE IF EXISTS", ranks_nm)), add = TRUE)
  ranks <- dplyr::union_all(side("pre_root", 1L), side("post_root", 0L)) %>%
    dplyr::filter(.data$root != 0) %>%
    dplyr::group_by(dplyr::across(dplyr::all_of(c(by, "root")))) %>%
    dplyr::summarise(n_pre = sum(.data$pre, na.rm = TRUE), n = dplyr::n(),
                     .groups = "drop") %>%
    dplyr::mutate(n_post = .data$n - .data$n_pre) %>%
    dplyr::left_join(tt, by = "root") %>%
    dplyr::mutate(tier_rank = dplyr::coalesce(.data$tier_rank, !!rest_rank)) %>%
    dplyr::group_by(dplyr::across(dplyr::all_of(by))) %>%
    dbplyr::window_order(.data$tier_rank, dplyr::desc(.data$n), .data$root) %>%
    dplyr::mutate(rank = dplyr::row_number()) %>%
    dplyr::ungroup() %>%
    dplyr::filter(.data$rank <= nmax) %>%
    dplyr::compute(name = ranks_nm)

  # a connection is captured at the larger of its two bodies' ranks; unranked
  # bodies (root 0, beyond nmax) get nmax + 1, since SQL GREATEST() would
  # otherwise skip the NULL rank
  rk <- ranks %>% dplyr::select(dplyr::all_of(by), "root", "rank")
  both <- syn %>%
    dplyr::left_join(dplyr::rename(rk, pre_root = "root", rpre = "rank"),
                     by = c(by, "pre_root")) %>%
    dplyr::left_join(dplyr::rename(rk, post_root = "root", rpost = "rank"),
                     by = c(by, "post_root")) %>%
    dplyr::transmute(dplyr::across(dplyr::all_of(by)),
                     rank = pmax(dplyr::coalesce(.data$rpre, !!(nmax + 1L)),
                                 dplyr::coalesce(.data$rpost, !!(nmax + 1L)))) %>%
    dplyr::filter(.data$rank <= nmax) %>%
    dplyr::count(dplyr::across(dplyr::all_of(c(by, "rank"))), name = "n_both")

  res <- ranks %>%
    dplyr::left_join(both, by = c(by, "rank")) %>%
    dplyr::collect() %>%
    dplyr::mutate(dplyr::across(c("rank"), as.integer),
                  dplyr::across(c("n", "n_pre", "n_post", "n_both"),
                                ~ dplyr::coalesce(as.numeric(.x), 0)))
  res <- if (length(by)) dplyr::left_join(res, totals, by = by)
  else dplyr::cross_join(res, totals)
  res %>%
    dplyr::group_by(dplyr::across(dplyr::all_of(by))) %>%
    dplyr::arrange(.data$rank, .by_group = TRUE) %>%
    dplyr::mutate(dplyr::across(c("n_pre", "n_post", "n_both"),
                                ~ cumsum(.x) / .data$total,
                                .names = "frac_{sub('n_', '', .col)}")) %>%
    dplyr::ungroup() %>%
    dplyr::mutate(tier = factor(c(levs, rest)[.data$tier_rank],
                                levels = c(levs, rest))) %>%
    dplyr::select(dplyr::all_of(by), "rank", "root", "tier", "n", "total",
                  dplyr::starts_with("frac_"))
}

capture_cols <- c("rank", "root", "tier", "n", "total",
                  "frac_pre", "frac_post", "frac_both")

# the grouping columns of a capture data frame
capture_by <- function(x) setdiff(colnames(x), capture_cols)

#' @rdname aedes_synapse_capture
#' @param x A data frame from `aedes_synapse_capture()`, or a subset of its
#'   rows that keeps the last body of each tier.
#' @param at Ranks to report the capture at, as well as at the end of each
#'   tier.
#' @param digits The number of decimal places to round the fractions to.
#' @return For `aedes_capture_summary()`, a data frame with the grouping
#'   columns, `point` (e.g. `"end of A"`), `rank` and the three fractions.
#' @export
aedes_capture_summary <- function(x, at = c(100000L, 500000L), digits = 3) {
  by <- capture_by(x)
  ends <- x %>%
    dplyr::group_by(dplyr::across(dplyr::all_of(c(by, "tier")))) %>%
    dplyr::slice_max(.data$rank, n = 1) %>%
    dplyr::ungroup() %>%
    dplyr::mutate(point = paste("end of", .data$tier))
  ats <- x %>% dplyr::filter(.data$rank %in% at) %>%
    dplyr::mutate(point = paste("rank", format(.data$rank, big.mark = ",",
                                               trim = TRUE)))
  dplyr::bind_rows(ends, ats) %>%
    dplyr::select(dplyr::all_of(by), "point", "rank", dplyr::starts_with("frac_")) %>%
    dplyr::mutate(dplyr::across(dplyr::starts_with("frac_"), ~ round(.x, digits)))
}

#' Plot cumulative synapse capture
#'
#' @description Plots the capture curves from [aedes_synapse_capture()], with
#'   the synapse count of each ranked body underneath, and one panel per group
#'   when capture was computed `by` a column.
#'
#' @param x A data frame from [aedes_synapse_capture()], or a subset of its
#'   rows (e.g. every tenth rank).
#' @param tier_labels Legend labels for the tiers, named by tier.
#' @param colours Line colours, named by tier. The default has distinct
#'   colours for up to ten tiers.
#' @param ymax The synapse count shown at the top of the plot (on the right
#'   hand axis); bodies with more synapses are drawn at `ymax`.
#' @param title,subtitle Passed to [ggplot2::labs()].
#' @return A ggplot object.
#' @export
#' @examples
#' \dontrun{
#' cap <- aedes_synapse_capture(aedes_synapse_data())
#' aedes_plot_capture(cap, title = "Aedes synapse capture")
#' }
aedes_plot_capture <- function(x, tier_labels = NULL, colours = NULL,
                               ymax = 5000, title = NULL, subtitle = NULL) {
  if (!requireNamespace("ggplot2", quietly = TRUE))
    stop("Please install ggplot2 to plot synapse capture", call. = FALSE)
  by <- capture_by(x)
  x$tier <- as.factor(x$tier)
  tiers <- levels(droplevels(x$tier))
  if (is.null(colours)) {
    pal <- c("#2ca02c", "#ff7f0e", "#1f77b4", "#d62728", "#9467bd",
             "#8c564b", "#e377c2", "#7f7f7f", "#bcbd22", "#17becf")
    colours <- stats::setNames(rep_len(pal, length(tiers)), tiers)
  }
  if (is.null(tier_labels)) tier_labels <- stats::setNames(tiers, tiers)
  metrics <- c(frac_pre = "presynaptic side", frac_post = "postsynaptic side",
               frac_both = "connection (both sides)")
  x$panel <- if (length(by))
    sprintf("%s (%s synapses)", do.call(paste, c(x[by], sep = " / ")),
            format(x$total, big.mark = ",", trim = TRUE)) else ""
  d <- dplyr::bind_rows(lapply(names(metrics), function(m)
    dplyr::mutate(x[c("panel", "rank", "tier")], frac = x[[m]],
                  metric = metrics[[m]])))
  lab <- d %>%
    dplyr::group_by(.data$panel, .data$metric) %>%
    dplyr::slice_max(.data$rank, n = 1, with_ties = FALSE) %>%
    dplyr::ungroup() %>%
    dplyr::mutate(vjust = ifelse(.data$metric == metrics[["frac_both"]], 1.6, -0.6))
  aes <- ggplot2::aes
  p <- ggplot2::ggplot(d, aes(.data$rank, .data$frac)) +
    ggplot2::geom_line(data = x, aes(.data$rank, pmin(.data$n, ymax) / ymax,
                                     group = .data$tier),
                       colour = "navy", linewidth = 0.4, alpha = 0.6) +
    ggplot2::geom_line(aes(colour = .data$tier,
                           group = interaction(.data$metric, .data$tier)),
                       linewidth = 1.2) +
    ggplot2::geom_text(data = lab, aes(label = .data$metric, vjust = .data$vjust),
                       hjust = 1, size = 3.2) +
    ggplot2::scale_colour_manual(values = colours, labels = tier_labels) +
    ggplot2::scale_y_continuous(
      limits = c(0, 1), breaks = seq(0, 1, .2),
      name = "fraction of synapses captured",
      sec.axis = ggplot2::sec_axis(
        ~ . * ymax, breaks = pretty(c(0, ymax)),
        name = sprintf("synapses per body (capped at %s)", format(ymax, big.mark = ",")))
    ) +
    ggplot2::scale_x_continuous(
      labels = function(b) format(b, big.mark = ",", scientific = FALSE, trim = TRUE),
      name = "body rank (by tier, then by synapse count within each)"
    ) +
    ggplot2::labs(title = title, subtitle = subtitle, colour = "tier") +
    ggplot2::theme_minimal(base_size = 12) +
    ggplot2::theme(legend.position = "bottom",
                   strip.text = ggplot2::element_text(face = "bold", hjust = 0),
                   axis.title.y.right = ggplot2::element_text(colour = "navy"),
                   axis.text.y.right = ggplot2::element_text(colour = "navy"))
  if (length(by))
    p <- p + ggplot2::facet_wrap(~panel, ncol = 1)
  p
}

#' Find synapses inside a mesh
#'
#' @description Returns the ids of the synapses whose location (the midpoint
#'   of their pre and postsynaptic points) lies inside any of the given
#'   meshes, e.g. to label synapses by brain region.
#'
#' @details A single pass over `syn` keeps the synapses inside the bounding
#'   box of any of the meshes; only those are read into R and tested against
#'   each mesh with [nat::pointsinside()], which is much faster when the
#'   natcpp package is installed (you are reminded once per session if not).
#'
#' @param surf A mesh (anything [rgl::as.tmesh3d()] accepts, e.g. a `mesh3d`
#'   or `hxsurf`) or a list of them, in nm.
#' @param syn A lazy table of synapses with positions: columns `id` and
#'   `pre_x`...`post_z` in raw voxels, such as `aedes_synapse_data(details =
#'   TRUE)`. A data frame with these columns also works.
#' @param vd Voxel dimensions in nm, to convert `syn`'s positions to nm.
#' @return An integer vector of synapse ids.
#' @export
#' @examples
#' \dontrun{
#' neuropil_ids <- aedes_synapses_in_mesh(aedes_neuropil_mesh)
#' }
aedes_synapses_in_mesh <- function(surf, syn = aedes_synapse_data(details = TRUE),
                                   vd = aedes_voxdims()) {
  meshes <- if (identical(class(surf), "list")) surf else list(surf)
  # rgl (always installed with nat) has the generic, nat the hxsurf method
  meshes <- lapply(meshes, rgl::as.tmesh3d)
  inbox <- Reduce(function(a, b) rlang::expr(!!a | !!b), lapply(meshes, function(m) {
    r <- apply(m$vb[1:3, , drop = FALSE], 1, range)
    rlang::expr(dplyr::between(.data$x, !!r[1, 1], !!r[2, 1]) &
                  dplyr::between(.data$y, !!r[1, 2], !!r[2, 2]) &
                  dplyr::between(.data$z, !!r[1, 3], !!r[2, 3]))
  }))
  cand <- syn %>%
    dplyr::transmute(id = .data$id,
                     x = (.data$pre_x + .data$post_x) * !!(vd[[1]] / 2),
                     y = (.data$pre_y + .data$post_y) * !!(vd[[2]] / 2),
                     z = (.data$pre_z + .data$post_z) * !!(vd[[3]] / 2)) %>%
    dplyr::filter(!!inbox) %>%
    dplyr::collect()
  if (!nrow(cand)) return(integer())
  if (!requireNamespace("natcpp", quietly = TRUE))
    rlang::inform("Install natcpp for a much faster inside test with many synapses",
                  .frequency = "once", .frequency_id = "aedes_natcpp")
  xyz <- as.matrix(cand[c("x", "y", "z")])
  inside <- Reduce(`|`, lapply(meshes, function(m) nat::pointsinside(xyz, m)))
  as.integer(cand$id[inside])
}
