## Builds inst/extdata/aedes_aedesSym2_tps.rds, used by aedes_mirror().
##
## The landmarks map Aedes space to a symmetric space (microns) and were refitted
## (2026-12-24) to 2,078 curated 1 left : 1 right neuron pairs with
## 2026-12-24-lrmirror-fit.py in https://github.com/flyconnectome/2025aedes.
##
## The result is an ordinary nat::tpsreg object plus the solved spline
## coefficients in both directions, since solving ~4,000 landmarks takes several
## seconds each way.
##
## Rscript data-raw/aedes_mirror_tps.R <path/to/aedesSym2_landmarks_um.csv>

csv <- commandArgs(TRUE)[1]
stopifnot(file.exists(csv))
lm <- as.matrix(read.csv(csv))
aedes <- unname(lm[, c("x", "y", "z")])
sym <- unname(lm[, c("sx", "sy", "sz")])

lambda <- 1e-8
solve_tps <- function(from, to)
  unname(Morpho::computeTransform(x = to, y = from, type = "tps",
                                  lambda = lambda)$coeff)

reg <- nat::tpsreg(sample = aedes, reference = sym, lambda = lambda)
reg$coeff <- solve_tps(aedes, sym)
reg$coeff_rev <- solve_tps(sym, aedes)

saveRDS(reg, "inst/extdata/aedes_aedesSym2_tps.rds", compress = "xz")
