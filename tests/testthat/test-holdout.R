test_that("holdout plots are near the study area, a fixed fraction, and reproducible", {
  skip_on_cran()
  sa <- terra::vect("POLYGON ((0 0, 100000 0, 100000 100000, 0 100000, 0 0))", crs = "EPSG:3348")
  xy <- data.frame(OrigPlotID1 = sprintf("p%03d", 1:40),
                   x = c(seq(5000, 95000, length.out = 20), seq(130000, 900000, length.out = 20)), y = 50000)
  pts <- terra::vect(xy, geom = c("x", "y"), crs = "EPSG:3348")
  h1 <- holdoutPlots(pts, sa, buffer = 50000, fraction = 0.25)
  h2 <- holdoutPlots(pts, sa, buffer = 50000, fraction = 0.25)
  expect_identical(h1, h2)
  near <- c(sprintf("p%03d", 1:20), "p021")   # p021 is at 130 km: within 50 km of the edge
  expect_true(all(h1 %in% near))
  expect_length(h1, round(0.25 * length(near)))
  expect_length(holdoutPlots(pts, sa, fraction = 0), 0)
})

test_that("holdout selection leaves the session's random numbers alone", {
  skip_on_cran()
  sa <- terra::vect("POLYGON ((0 0, 1 0, 1 1, 0 1, 0 0))", crs = "EPSG:3348")
  pts <- terra::vect(data.frame(OrigPlotID1 = c("a", "b"), x = 0.5, y = 0.5), geom = c("x", "y"), crs = "EPSG:3348")
  set.seed(1)
  before <- .Random.seed
  holdoutPlots(pts, sa, fraction = 0.5)
  expect_identical(.Random.seed, before)
})

test_that("holdout scores use the mean of the fold models, as LandR.CS does", {
  skip_on_cran()
  local_fixed_tuning()
  dat <- fake_psp(150L)
  dat[, mortality := pmax(0, 5 + MAT + stats::rnorm(.N))]
  g <- runXGBOOST(dat[, -"mortality"], nFolds = 3, colnamesResp = "logGrowth", eval_metric = "rmse",
                  groups = rep(1:30, each = 5))
  m <- runXGBOOST(dat[, -"logGrowth"], nFolds = 3, colnamesResp = "mortality", eval_metric = "rmse",
                  groups = rep(1:30, each = 5))
  newd <- dat[1:10]
  p <- .ensemblePredict(g, newd)
  manual <- rowMeans(sapply(g, function(f) predict(f$mod, newd[, c("MAT", "CMI", "B")])))
  expect_equal(p, manual)
  sc <- scoreHoldout(g, m, newd, plotIDs = rep(1:5, each = 2), nBoot = 20)
  expect_setequal(sc$model, c("growth", "mortality"))
  expect_true(all(sc$R2_lo <= sc$R2_hi))
  expect_equal(unique(sc$nPlots), 5L)
  expect_equal(nrow(attr(sc, "predictions")), 20L)
})
