## Builds inst/extdata/aedes_aedesSym2_tps.rds, used by aedes_mirror(). Step 3 of
## 3, after aedes_mirror_fetch.R and aedes_mirror_fit.py.
##
## The landmarks map Aedes space to a symmetric space (microns) and were refitted
## (2026-12-24) to 2,078 curated 1 left : 1 right neuron pairs with
## data-raw/aedes_mirror_fit.py.
##
## The splines are solved here in both directions, since solving ~4,000 landmarks
## takes several seconds each way. Each is a Morpho tpsCoeff object, to be used
## with Morpho::applyTransform().
##
## Rscript data-raw/aedes_mirror_tps.R <path/to/aedesSym2_landmarks_um.csv>

csv <- commandArgs(TRUE)[1]
stopifnot(file.exists(csv))
lm <- as.matrix(read.csv(csv))
aedes <- unname(lm[, c("x", "y", "z")])
sym <- unname(lm[, c("sx", "sy", "sz")])

solve_tps <- function(from, to) {
  trafo <- Morpho::computeTransform(x = to, y = from, type = "tps")
  trafo$coeff <- unname(trafo$coeff)
  trafo
}

saveRDS(
  list(to_sym = solve_tps(aedes, sym), from_sym = solve_tps(sym, aedes)),
  "inst/extdata/aedes_aedesSym2_tps.rds",
  compress = "xz"
)
