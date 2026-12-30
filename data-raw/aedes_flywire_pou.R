## Build the bundled Aedes <-> FlyWire OPTIC-LOBE BLENDS (2026-12-30; both directions).
##
## The 2025aedes repo (https://github.com/flyconnectome/2025aedes) blends its own whole-brain bridge
## (ca-own) with Seba/Bella's v5 TPS: Seba's map inside the FlyWire optic-lobe neuropils ME, LO, LOP, AME,
## a smooth switch over 40 um outside them, and ca-own everywhere else (and within 8 um of the H1, LT51 and
## OA-AL2i1 neurons ca-own was trained on). Since 2026-12-30, 248 extra anchors hold v5 at the optic-lobe surface, so
## the medulla no longer leaves the aedes brain by up to 75 um. The blend wins on held-out optic-lobe neurons (82 visual projection
## pairs, aedes -> FlyWire NBLAST fw -0.50 -> -0.22, rv 0.13 -> 0.29) and ties ca-own elsewhere.
##
## That repo ships the blend as ONE self-contained R function (deform/output/wb_aedes2fafb_pou_lowres.rds,
## built by deform/R/build/export_pou_function.R). A serialised closure is a fragile thing to put in a
## package, so this script copies only its DATA (two precomputed TPS coefficient sets in nm, the FlyWire
## neuropil vertices, the region and protect points) into a plain list. R/xform_aedes.R applies it with
## .aedes_pou_apply(), the same arithmetic, and the check at the end of this script requires both to agree.
##
## Run from package root:
##   Rscript data-raw/aedes_flywire_pou.R
##   AEDES_DEFORM_REPO=/path/to/2025aedes Rscript data-raw/aedes_flywire_pou.R
deform_repo <- Sys.getenv("AEDES_DEFORM_REPO", "../2025aedes")
pkgload::load_all(quiet = TRUE)
# one blend per direction: the source function in 2025aedes -> the bundled data file here
directions <- list(
  list(source = "wb_aedes2fafb_pou_lowres.rds", out = "aedes_flywire_pou.rds", rev_dir = TRUE),   # aedes -> FlyWire
  list(source = "wb_fafb2aedes_pou_lowres.rds", out = "flywire_aedes_pou.rds", rev_dir = FALSE)   # FlyWire -> aedes
)
keep <- c("coef_ours", "coef_other", "vtx", "in_region", "in_vtx", "transition_um", "rev_dir",
          "protect_um", "protect_src_um", "protect_radius_um", "info")
for (d in directions) {
  source_file <- file.path(deform_repo, "deform", "output", d$source)
  pou_function <- readRDS(source_file)
  blend <- structure(mget(keep, envir = environment(pou_function)), class = "aedes_pou",
                     source = basename(source_file), created = as.character(Sys.Date()))
  stopifnot(identical(isTRUE(blend$rev_dir), d$rev_dir))
  out <- file.path("inst", "extdata", d$out)
  saveRDS(blend, out, compress = "xz")
  # the package's implementation must reproduce the source function (nm in, nm out)
  set.seed(1)
  test_points_nm <- blend$coef_ours$refmat[sample(nrow(blend$coef_ours$refmat), 5000), ]
  max_diff_nm <- max(abs(.aedes_pou_apply(test_points_nm, blend) - pou_function(test_points_nm)))
  cat(sprintf("wrote %s (%.1f MB); max difference vs the source function %.2e nm\n",
              out, file.size(out) / 1e6, max_diff_nm))
  stopifnot(max_diff_nm < 1)
}
