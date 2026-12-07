test_that("the climate window is the median fitting interval unless set, and is bounded", {
  skip_on_cran()
  expect_equal(suppressMessages(.climateWindow(NA, c(5, 6, 7, 7, 9))), 7L)
  expect_message(.climateWindow(NA, c(6, 7, 8)), "median remeasurement interval")
  expect_equal(.climateWindow(3L, c(5, 6, 7)), 3L)               # the parameter wins
  expect_equal(.climateWindow(NA, NULL), 1L)                     # no fitting data (supplied models)
  expect_warning(w <- .climateWindow(NA, c(12, 14, 15)), "more than 10")
  expect_equal(w, 10L)
  expect_equal(.climateWindow(NA, c(0.4, 0.5)), 1L)              # never below 1
})
