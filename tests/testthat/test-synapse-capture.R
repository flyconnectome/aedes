# the synapses of make_snapshot()'s s1 as a lazy duckdb table
capture_syn <- function() {
  i64 <- bit64::as.integer64
  syn <- data.frame(
    id = 1:10,
    pre_root = i64(c(10, 10, 10, 10, 20, 20, 30, 10, 0, 30)),
    post_root = i64(c(20, 20, 20, 30, 10, 10, 10, 10, 10, 0)),
    region = rep(c("X", "Y"), each = 5))
  dplyr::copy_to(synsnap_con(), syn, basename(tempfile("syn_")))
}

test_that("aedes_synapse_capture ranks by synapse count", {
  skip_if_no_duckdb()
  cap <- aedes_synapse_capture(capture_syn())
  expect_equal(as.character(cap$root), c("10", "20", "30"))
  expect_equal(cap$n, c(10, 5, 3))
  expect_equal(cap$total, rep(10, 3))
  expect_equal(cap$frac_pre, c(.5, .7, .9))
  expect_equal(cap$frac_post, c(.5, .8, .9))
  # a connection counts at the larger rank; root 0 is never captured
  expect_equal(cap$frac_both, c(.1, .6, .8))
  expect_equal(levels(cap$tier), "other")

  top <- aedes_synapse_capture(capture_syn(), nmax = 2)
  expect_equal(top, cap[1:2, ], ignore_attr = TRUE)
})

test_that("aedes_synapse_capture puts tiers first, in order", {
  skip_if_no_duckdb()
  tiers <- data.frame(root = bit64::as.integer64(c(20, 30)),
                      tier = factor(c("B", "A"), levels = c("A", "B")))
  cap <- aedes_synapse_capture(capture_syn(), tiers, rest = "C")
  expect_equal(as.character(cap$root), c("30", "20", "10"))
  expect_equal(as.character(cap$tier), c("A", "B", "C"))
  expect_equal(levels(cap$tier), c("A", "B", "C"))
  expect_equal(cap$frac_both, c(0, 0, .8))

  s <- aedes_capture_summary(cap, at = 2)
  expect_equal(s$point, c("end of A", "end of B", "end of C", "rank 2"))
  expect_equal(s$rank, c(1, 2, 3, 2))

  expect_error(aedes_synapse_capture(capture_syn(), tiers, rest = "A"), "rest")
  expect_error(aedes_synapse_capture(capture_syn(), rbind(tiers, tiers)),
               "one row per root")
  expect_error(aedes_synapse_capture(dplyr::collect(capture_syn())), "lazy")
})

test_that("aedes_synapse_capture works by group", {
  skip_if_no_duckdb()
  cap <- aedes_synapse_capture(capture_syn(), by = "region")
  x <- cap[cap$region == "X", ]
  expect_equal(as.character(x$root), c("10", "20", "30"))
  expect_equal(x$total, rep(5, 3))
  expect_equal(x$frac_both, c(0, .8, 1))
  y <- cap[cap$region == "Y", ]
  expect_equal(y$total, rep(5, nrow(y)))
  expect_equal(tail(y$frac_pre, 1), .8)
  expect_setequal(aedes_capture_summary(cap)$region, c("X", "Y"))
  skip_if_not_installed("ggplot2")
  expect_s3_class(aedes_plot_capture(cap), "ggplot")
})

test_that("aedes_synapses_in_mesh", {
  cube <- function(lo, hi)
    rgl::as.mesh3d(nat::boundingbox(rbind(rep(lo, 3), rep(hi, 3))))
  # midpoints: (5,5,5) in cube 1, (15,5,5) in neither, (25,25,25) in cube 2
  syn <- data.frame(id = 1:3,
                    pre_x = c(4, 14, 24), post_x = c(6, 16, 26),
                    pre_y = c(5, 5, 25), post_y = c(5, 5, 25),
                    pre_z = c(5, 5, 25), post_z = c(5, 5, 25))
  expect_equal(aedes_synapses_in_mesh(cube(0, 10), syn, vd = c(1, 1, 1)), 1L)
  expect_equal(aedes_synapses_in_mesh(list(cube(0, 10), cube(20, 30)), syn,
                                      vd = c(1, 1, 1)), c(1L, 3L))
  # positions are scaled to nm
  expect_equal(aedes_synapses_in_mesh(cube(0, 12), syn, vd = c(1, 1, 2)), 1L)
  expect_equal(aedes_synapses_in_mesh(cube(0, 12), syn, vd = c(1, 1, 3)),
               integer())
  expect_equal(aedes_synapses_in_mesh(cube(100, 110), syn, vd = c(1, 1, 1)),
               integer())
})
