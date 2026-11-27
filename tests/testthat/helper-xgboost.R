## Shared by the tests of R/xgboost_caret_flow.R and R/holdout.R; testthat loads helper-*.R first.

## Made-up plot data: three predictors and a growth response that depends on them, `n` rows; with
## `years`, a `year` column cycles through them (runXGBOOST() then cross-validates in time order).
fake_psp <- function(n = 120L, years = NULL) {
  withr::local_seed(1L)
  d <- data.table::data.table(
    MAT = stats::runif(n, -5, 5),
    CMI = stats::runif(n, -20, 40),
    B = stats::runif(n, 0, 300)
  )
  d[, logGrowth := 0.3 * MAT + 0.02 * CMI - 0.001 * B + stats::rnorm(n, sd = 0.2)]
  if (length(years)) {
    d[, year := rep_len(years, n)]
  }
  d[]
}

## Replace .tunexgboost() with fixed, small settings for one test: its full grid takes minutes.
local_fixed_tuning <- function(frame = parent.frame()) {
  old <- .tunexgboost
  assign(
    ".tunexgboost",
    function(...) {
      data.frame(
        nrounds = 20,
        max_depth = 2,
        eta = 0.3,
        gamma = 0,
        colsample_bytree = 1,
        min_child_weight = 1,
        subsample = 1
      )
    },
    envir = globalenv()
  )
  withr::defer(assign(".tunexgboost", old, envir = globalenv()), envir = frame)
}

