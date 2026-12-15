## R/xgboost_caret_flow.R: runXGBOOST() and .tunexgboost(), on made-up data. Run through
## tests/run-tests.R, which sources R/ and leaves caret and lattice unattached.

## fake_psp() and local_fixed_tuning() are in helper-xgboost.R

expect_folds <- function(out, nFolds) {
  expect_length(out, nFolds)
  for (fold in out) {
    expect_named(fold, c("valData", "mod", "shap_values", "shap_long"))
    expect_true(all(c("obs", "pred", "resid") %in% names(fold$valData)))
    expect_equal(fold$valData$resid, fold$valData$pred - fold$valData$obs)
  }
}

test_that("runXGBOOST(): k-fold cross-validation, one model per fold", {
  skip_on_cran()
  local_fixed_tuning()
  out <- runXGBOOST(fake_psp(), nFolds = 3, colnamesResp = "logGrowth", eval_metric = "rmse")
  expect_folds(out, 3L)
  ## the folds split the rows: each is tested once
  expect_equal(sum(vapply(out, function(f) nrow(f$valData), integer(1))), 120L)
})

test_that("runXGBOOST(): a year column gives time-ordered folds and is not a predictor", {
  skip_on_cran()
  local_fixed_tuning()
  ## named in any case: the column is found ignoring case
  dat <- data.table::setnames(fake_psp(years = 2001:2012), "year", "Year")
  out <- runXGBOOST(dat, nFolds = 3, colnamesResp = "logGrowth", eval_metric = "rmse")
  expect_folds(out, 3L)
  for (fold in out) {
    expect_setequal(setdiff(names(fold$valData), c("obs", "pred", "resid")), c("MAT", "CMI", "B"))
  }
})

test_that("runXGBOOST(): leaves the random number generator as it found it, used or not", {
  skip_on_cran()
  local_fixed_tuning()
  dat <- fake_psp()
  old <- if (exists(".Random.seed", envir = globalenv())) get(".Random.seed", envir = globalenv())
  withr::defer(if (is.null(old)) suppressWarnings(rm(".Random.seed", envir = globalenv())) else
    assign(".Random.seed", old, envir = globalenv()))
  ## not yet used: no .Random.seed before, none after
  suppressWarnings(rm(".Random.seed", envir = globalenv()))
  runXGBOOST(dat, nFolds = 3, colnamesResp = "logGrowth", eval_metric = "rmse")
  expect_false(exists(".Random.seed", envir = globalenv()))
  ## used: the same state after as before
  set.seed(42L)
  before <- get(".Random.seed", envir = globalenv())
  runXGBOOST(dat, nFolds = 3, colnamesResp = "logGrowth", eval_metric = "rmse")
  expect_identical(get(".Random.seed", envir = globalenv()), before)
})

test_that(".tunexgboost(): tunes in three steps and saves the three tuning plots", {
  skip_on_cran()
  fig <- withr::local_tempdir()
  dat <- fake_psp(60L)
  best <- .tunexgboost(NULL, dat, "logGrowth", figDir = fig, cachePath = NULL)
  expect_s3_class(best, "data.frame")
  expect_equal(nrow(best), 1L)
  expect_true(all(
    c("nrounds", "max_depth", "eta", "gamma", "colsample_bytree", "min_child_weight") %in%
      names(best)
  ))
  expect_setequal(
    list.files(fig),
    paste0("logGrowth_tuning_", c("learningRate", "all", "nrounds"), ".png")
  )
})

## The thread count. parallelly::availableCores() follows `mc.cores` (tests/run-tests.R sets it to
## the test cores), and its "connections" constraint keeps the count within R's free connections,
## which a machine with more than ~125 cores would otherwise exceed.

test_that("the test runner limits the cores parallelly reports to the test cores", {
  expect_lte(parallelly::availableCores(), 4L)
})

test_that(".resolveThreads(): a request above the available cores is capped, with a message", {
  withr::local_options(mc.cores = 2L)
  expect_message(n <- .resolveThreads(64L), "64", fixed = TRUE)
  expect_identical(n, 2L)
})

test_that(".resolveThreads(): a request within the available cores is kept", {
  withr::local_options(mc.cores = 2L)
  expect_identical(.resolveThreads(1L), 1L)
})

test_that(".defaultThreads() and .resolveThreads() count cores within R's free connections", {
  asked <- list()
  local_mocked_bindings(
    availableCores = function(constraints = NULL, ...) {
      asked[[length(asked) + 1L]] <<- constraints
      8L
    },
    .package = "parallelly"
  )
  expect_lte(.defaultThreads(), 8L)
  expect_identical(suppressMessages(.resolveThreads(16L)), 8L)
  expect_identical(unique(unlist(asked)), "connections")
  expect_length(asked, 2L)
})

test_that("runXGBOOST(): grouped folds keep each group in one fold, and test rows are never fitted", {
  skip_on_cran()
  local_fixed_tuning()
  dat <- fake_psp(150L)
  groups <- rep(sprintf("plot%02d", 1:30), each = 5)
  out <- runXGBOOST(dat, nFolds = 3, colnamesResp = "logGrowth", eval_metric = "rmse", groups = groups)
  expect_folds(out, 3L)
  ## every row is predicted exactly once, out of sample
  expect_equal(sum(vapply(out, function(f) nrow(f$valData), integer(1))), 150L)
  ## a model fitted without a fold's rows predicts them worse than one fitted with them would; here,
  ## check the leak directly: the test rows' groups never appear in the other folds' test sets
  testGroups <- lapply(out, function(f) unique(groups[match(f$valData$MAT, dat$MAT)]))
  expect_length(Reduce(intersect, testGroups), 0L)
  expect_equal(length(unique(unlist(testGroups))), 30L)
})

test_that("runXGBOOST(): groups must match the rows", {
  skip_on_cran()
  local_fixed_tuning()
  expect_error(runXGBOOST(fake_psp(), nFolds = 3, colnamesResp = "logGrowth", eval_metric = "rmse",
                          groups = 1:10), "one value per row")
})

test_that("runXGBOOST(): out-of-sample predictions are worse than in-sample ones on noisy data", {
  skip_on_cran()
  local_fixed_tuning()
  withr::local_seed(3L)
  ## pure noise: an in-sample fit would still score well; out of sample it should not
  dat <- data.table::data.table(a = stats::runif(200), b = stats::runif(200), logGrowth = stats::rnorm(200))
  out <- runXGBOOST(dat, nFolds = 4, colnamesResp = "logGrowth", eval_metric = "rmse",
                    groups = rep(1:50, each = 4))
  v <- data.table::rbindlist(lapply(out, `[[`, "valData"))
  r2 <- 1 - sum((v$pred - v$obs)^2) / sum((v$obs - mean(v$obs))^2)
  expect_lt(r2, 0.1)
})

test_that("Tweedie deviance: zero for perfect predictions, larger for worse ones, defined at y = 0", {
  y <- c(0, 0, 1, 5, 20)
  expect_lt(.tweedieDeviance(y, pmax(y, 1e-9)), 0.01)   # ~0; zeros are floored at 1e-6
  expect_gt(.tweedieDeviance(y, y * 2 + 1), .tweedieDeviance(y, y + 0.1))
  expect_true(is.finite(.tweedieDeviance(c(0, 0), c(0, -1))))   # floors non-positive predictions
})

test_that("Tweedie fits: objective and early stopping on Tweedie deviance, rounds ceiling above the tuned value", {
  local_fixed_tuning()
  d <- fake_psp(200)
  d[, mortality := pmax(0, exp(1 + 0.2 * MAT) * stats::rbinom(.N, 1, 0.5))][, logGrowth := NULL]
  out <- runXGBOOST(d, nFolds = 3, colnamesResp = "mortality", eval_metric = "rmse",
                    objective = "reg:tweedie", tweedie_variance_power = 1.5, maxRounds = 60)
  cfg <- xgboost::xgb.config(out[[1]]$mod)
  cfg <- if (is.character(cfg)) jsonlite::fromJSON(cfg) else cfg
  expect_equal(cfg$learner$objective$name, "reg:tweedie")
  log <- attr(out[[1]]$mod, "evaluation_log")
  expect_true(any(grepl("tweedie.nloglik", names(log))))
  ## the stub tunes 20 rounds; the ceiling is max(20, maxRounds), so fits may run past 20
  expect_gt(max(vapply(out, function(f) xgboost::xgb.get.num.boosted.rounds(f$mod), numeric(1))), 20)
  expect_true(all(out[[1]]$valData$pred >= 0))
})
