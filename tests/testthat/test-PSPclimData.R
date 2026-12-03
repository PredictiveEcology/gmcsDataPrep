test_that("PSP climate: the older ClimateNA export (id1, id2, -9999) is standardised", {
  skip_on_cran()
  old <- data.table::data.table(id1 = c("a", "a", "b"), id2 = NA, Year = c(2000, 2001, 2000),
                                MAT = c(1.5, 2, -9999), MAP = c(500, 510, -9999))
  out <- .cleanPSPclimData(old)
  expect_named(out, c("OrigPlotID1", "Year", "MAT", "MAP"))
  expect_equal(out$OrigPlotID1, c("a", "a"))
})

test_that("PSP climate: the current ClimateNA export (OrigPlotID1, NA) is standardised", {
  skip_on_cran()
  cur <- data.table::data.table(OrigPlotID1 = c("a", "b", "c"), Year = 2000,
                                MAT = c(1.5, NA, 3), MAP = c(500, NA, 520))
  out <- .cleanPSPclimData(cur)
  expect_equal(out$OrigPlotID1, c("a", "c"))
  expect_false(anyNA(out$MAT))
})

test_that("PSP climate: missing id or MAT columns fail clearly", {
  skip_on_cran()
  expect_error(.cleanPSPclimData(data.table::data.table(plot = "a", MAT = 1)), "OrigPlotID1")
  expect_error(.cleanPSPclimData(data.table::data.table(OrigPlotID1 = "a", MAP = 1)), "MAT")
})
