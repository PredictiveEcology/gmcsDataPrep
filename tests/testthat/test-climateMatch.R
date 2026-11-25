test_that("plot normals average over the normal period only", {
  skip_on_cran()
  clim <- data.table::data.table(OrigPlotID1 = rep(c("a", "b"), each = 3), Year = rep(c(1990, 1995, 2000), 2),
                                 MAT = c(100, 1, 3, 5, 5, 5))
  n <- .plotClimateNormals(clim, "MAT", 1991:2020)
  expect_equal(n[OrigPlotID1 == "a", MAT], 2)
  expect_equal(n[OrigPlotID1 == "b", MAT], 5)
})

test_that("distance is to the nearest study area climate, in study area SD units", {
  skip_on_cran()
  target <- data.table::data.table(MAT = c(0, 2), MAP = c(10, 10))  # sd(MAT) = sqrt(2); sd(MAP) = 0 -> 1
  plots <- data.table::data.table(OrigPlotID1 = c("in", "near", "far"), MAT = c(2, 2 + sqrt(2), 20),
                                  MAP = c(10, 10, 10))
  d <- .climateDistance(plots, target)
  expect_equal(d[OrigPlotID1 == "in", climDist], 0)
  expect_equal(d[OrigPlotID1 == "near", climDist], 1)
  expect_gt(d[OrigPlotID1 == "far", climDist], 10)
})

test_that("plots are selected from the study area's climate, including areas without plots", {
  skip_on_cran()
  # two climates in the study area; plots exist only far from the study area, but one matches its colder part
  mat <- terra::rast(nrows = 2, ncols = 2, vals = c(0, 0, 5, 5))
  map <- terra::rast(nrows = 2, ncols = 2, vals = c(500, 500, 500, 500))
  normals <- list(MAT_normal = mat, MAP_normal = map)
  clim <- data.table::data.table(OrigPlotID1 = rep(c("cold", "hot"), each = 2), Year = rep(c(1995, 2005), 2),
                                 MAT = c(0, 0, 30, 30), MAP = 500)
  m <- climateMatchPSP(clim, normals, c("MAT", "MAP"), 1991:2020, threshold = 1, nSample = 4)
  expect_true(m[OrigPlotID1 == "cold", selected])
  expect_false(m[OrigPlotID1 == "hot", selected])
})

test_that("missing normals and empty masks fail clearly", {
  skip_on_cran()
  r <- terra::rast(nrows = 2, ncols = 2, vals = 1)
  expect_error(.studyAreaClimate(list(MAT_normal = r), c("MAT", "CMI")), "CMI_normal")
  expect_error(.studyAreaClimate(list(MAT_normal = r), "MAT", mask = r * 0, nSample = 4), "no study area cells")
})

test_that("too few matching plots: the threshold is raised to keep minPlots, with a warning", {
  skip_on_cran()
  normals <- list(MAT_normal = terra::rast(nrows = 2, ncols = 2, vals = c(0, 0, 1, 1)))
  clim <- data.table::data.table(OrigPlotID1 = rep(letters[1:5], each = 2), Year = 2000,
                                 MAT = rep(c(0, 3, 6, 9, 12), each = 2))
  expect_warning(m <- climateMatchPSP(clim, normals, "MAT", 1991:2020, threshold = 1, nSample = 4, minPlots = 3),
                 "only 1 PSPs")
  expect_equal(sum(m$selected), 3)
  expect_equal(m[selected == TRUE, sort(OrigPlotID1)], c("a", "b", "c"))
  expect_gt(attr(m, "threshold"), 1)
  ## enough plots: no warning, threshold unchanged
  expect_silent(m2 <- climateMatchPSP(clim, normals, "MAT", 1991:2020, threshold = 100, nSample = 4, minPlots = 3))
  expect_equal(attr(m2, "threshold"), 100)
})
