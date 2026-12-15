#' Wrapper for XGBoost
#'
#' Tune, fits and tests XGBoost models with
#' k-fold cross-validation.
#'
#' @param dat a `data.table` containing predictors and response variable.
#' @param dig a digest passed to `Cache(..., .cacheExtra)` to bypass digesting
#'    `dat`. Often `dig` is a digest of `dat`.
#' @param nFolds number of folds for cross-validating the final model
#'    (i.e. the model using tuned parameters).
#' @param colnamesResp Name of column in `dat` to use as response variable.
#'    All other columns will be used as predictors
#' @param objective the objective function to use in `xgboost`, both when tuning (caret) and fitting.
#'   `NULL`: xgboost's default (`reg:squarederror`).
#' @param tweedie_variance_power with `objective = "reg:tweedie"`, the variance power (1-2).
#' @param interaction_constraints passed to `xgboost::xgboost`.
#'    By default no interaction constraints.
#' @param eval_metric the metric by which to evaluate fit. 
#' @param SHAPthresh. Quantile threshold used for feature (i.e. variable) selection
#'    based on SHAP values. Features with SHAP values below the quantile threshold
#'    are excluded and the model re-run. A warning is issued if this resulted in poorer
#'    performace (based on AUC score), in which case one may consider relaxing (i.e. lowering)
#'    the threshold.
#' @param figDir if not `NULL`, diagnostic tuning plots will be saved to this directory.
#' @param cachePath directory to cache results - likely cachePath(sim) if running inside a simulation
#' @param nthreads number of CPU threads used by `xgboost`, both when tuning (via `caret`) and when fitting.
#'    `NULL` or `NA` uses `.defaultThreads()`, which leaves cores free for other users.
#' @param groups optional vector, one value per row of `dat` (e.g. the plot id). Rows of a group are
#'    always in the same fold, for tuning, early stopping and testing, so a model is never tested on a
#'    plot it was fitted to. Ignored with time-ordered folds.
#' @param earlyStopFraction fraction of each fold's training data (whole groups, if `groups` is
#'    given) set aside to decide when to stop boosting. The test fold is not used for this, so its
#'    predictions are out of sample.
#' @param maxRounds ceiling on boosting rounds per fold model: `max(tuned nrounds, maxRounds)`. Early stopping
#'    (100 rounds without improvement on the early-stopping plots) decides where each fit stops; the ceiling
#'    only needs to be high enough not to cut fits short. For `objective = "reg:tweedie"`, early stopping
#'    monitors the Tweedie negative log-likelihood, otherwise the last of `eval_metric`.
#'
#' @details Each fold's model is fitted on the other folds only and predicts its own fold, so the
#'    pooled `valData` are out-of-sample predictions. Hyperparameters are tuned once, by `caret`, with
#'    folds made the same way (grouped), on all the data; this leaves a small optimism in the
#'    out-of-sample fit, as a fully nested cross-validation would be far slower.
#'
#' @return a list (one entry per fold) of lists with:
#'   * `$mod`: fitted model
#'   * `shap_values`: SHAP values for the fitted model
#'   * `shap_long`: long version of the SHAP values for the fitted model (used for plotting)
#' @importFrom purrr pmap
#' @importFrom crayon cyan
#' @importFrom SHAPforxgboost shap.values
#' @importFrom reproducible Cache
runXGBOOST <- function(dat, dig = NULL, nFolds = 5, colnamesResp = "SEV_PROP",
                       eval_metric = c("auc", "rmse", "logloss"),
                       objective = NULL, tweedie_variance_power = NULL,
                       interaction_constraints = NULL, SHAPthresh = 0,
                       figDir = NULL, 
                       cachePath = NULL, nthreads = NULL, groups = NULL, earlyStopFraction = 0.1,
                       maxRounds = 1000L) {

  nthreads <- .resolveThreads(nthreads)

  # Add dummy variables for factor columns -- i.e., the random effects
  if (all(sapply(dat, is.numeric)) %in% FALSE)
    dat <- model.matrix(~ . + 0, data = dat) |>
      Cache(cachePath = cachePath, omitArgs = c("object", "data", "x"),
            .cacheExtra = dig,
            userTags = c("gmcsDataPrep", "xgboostFit", "modelMatrix")) # Creates dummy variables
  
  dat <- as.data.table(dat)
  if (!is.null(groups) && length(groups) != nrow(dat))
    stop("`groups` must have one value per row of `dat` (", nrow(dat), "); got ", length(groups),
         ". Were rows with missing values dropped?")
  
  ## a year column only orders the time-ordered folds below; it is dropped, so it is not a predictor
  yearColname <- grep("year", colnames(dat), ignore.case = TRUE, value = TRUE)
  colnamesPred <- setdiff(colnames(dat), c(colnamesResp, yearColname)) ## after model.matrix bcs colnames change
  
  ## Setup k-folds -----
  ## leave the random number generator as it was found: .Random.seed exists only once it is used
  if (exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)) {
    savedSeed <- get(".Random.seed", envir = .GlobalEnv)
    on.exit(assign(".Random.seed", savedSeed, envir = .GlobalEnv), add = TRUE)
  } else {
    on.exit(rm(".Random.seed", envir = .GlobalEnv), add = TRUE)
  }
  set.seed(12345) # so kfolds are same, so Caching works correctly below; if dat changes number of rows,
  # it will be a totally different sequence; but it will be the same sequence
  # if number of rows doesn't change
  
  ## each fold: rows to fit on (`train`) and rows to predict (`test`); they never overlap
  if (length(yearColname)) {
    crossValType <- "time-ordered"
    times <- unique(dat[[yearColname]])
    testLength <- 3
    initialWindow <- length(times) - testLength - nFolds + 1
    slices <- caret::createTimeSlices(times, initialWindow = initialWindow, testLength, fixedWindow = FALSE)
    folds <- Map(tr = slices$train, te = slices$test, function(tr, te) {
      list(train = which(dat[[yearColname]] %in% times[tr]), test = which(dat[[yearColname]] %in% times[te]))
    })
    groups <- NULL
  } else {
    crossValType <- if (is.null(groups)) "crossValidation" else "groupedCrossValidation"
    testFolds <- if (is.null(groups)) {
      caret::createFolds(dat[[colnamesResp]], k = nFolds, list = TRUE, returnTrain = FALSE)
    } else {
      lapply(caret::groupKFold(groups, k = nFolds), function(tr) setdiff(seq_len(nrow(dat)), tr))
    }
    folds <- lapply(testFolds, function(te) list(train = setdiff(seq_len(nrow(dat)), te), test = te))
  }
  nFolds <- length(folds)
  ## within each fold's training rows, set aside whole groups (or rows) for early stopping
  folds <- lapply(folds, function(f) {
    if (is.null(groups)) {
      es <- f$train[stats::runif(length(f$train)) < earlyStopFraction]
    } else {
      g <- unique(groups[f$train])
      esGroups <- g[stats::runif(length(g)) < earlyStopFraction]
      es <- f$train[groups[f$train] %in% esGroups]
    }
    c(f, list(fit = setdiff(f$train, es), earlyStop = es))
  })
  message("runXGBOOST: ", crossValType, ", ", nFolds, " folds; early stopping on ",
          round(100 * earlyStopFraction), "% of each fold's training ", if (is.null(groups)) "rows" else "groups")
  
  ## sample columns after setting seed for caching (if different, then cache is triggered)
  colOrder <- setdiff(colnames(dat), c(yearColname))
  colOrder <- sample(colOrder)
  dat <- dat[, ..colOrder]
  dig <- .robustDigest(dat)
  
  ## objective-specific arguments, passed identically to caret (tuning) and xgboost (fold fits), so both
  ## optimise the same loss; NULL entries are dropped
  objArgs <- Filter(Negate(is.null), list(objective = objective, tweedie_variance_power = tweedie_variance_power))
  ## early stopping monitors the loss being optimised: Tweedie's negative log-likelihood for reg:tweedie (listed
  ## last, so xgboost stops on it), otherwise `eval_metric` as given
  if (identical(objective, "reg:tweedie")) {
    p <- if (is.null(tweedie_variance_power)) 1.5 else tweedie_variance_power
    eval_metric <- c(setdiff(eval_metric, "rmse"), "rmse", paste0("tweedie-nloglik@", p))
  }

  ## Tune parameters on full data with caret first ----
  params <- .tunexgboost(dig,
                         dat[, .SD, .SDcols = c(colnamesPred, colnamesResp)],
                         colnamesResp = colnamesResp,
                         figDir, 
                         cachePath = cachePath,
                         nthreads = nthreads,
                         groups = groups,
                         objArgs = objArgs) |>
    # nthreads and figDir (differs by run name) do not change the result, so they should not invalidate the cache
    Cache(cachePath = cachePath, userTags = c("gmcsDataPrep", "xgboostFit", "tuneXGBoost"),
          omitArgs = c("nthreads", "figDir"))

  ## subset predictor data
  datPreds <- dat[, ..colnamesPred]
  
  st <- system.time(
    mm <- pmap(
      list(dataFolds = folds, kFold = seq(nFolds)),
      function(dataFolds, kFold) {
        ## fit on `fit`, stop early on `earlyStop` (both from the training folds), predict `test`
        allDataIDs <- c(dataFolds$fit, dataFolds$earlyStop)
        testIDs <- dataFolds$test
        esIDs <- dataFolds$earlyStop
        dig2 <- .robustDigest(dataFolds)
        
        # xgboost objects do not save with `qs` ... must be `rds`
        # opt <- options(reproducible.cacheSaveFormat = "rds")
        # on.exit(options(opt)) # redundant; but necessary if it fails during fit
        lowSHAPcols <- 1
        calcThresh <- TRUE
        # SHAPthresh <- 0.25  ## test
        cols2keep <- colnames(datPreds)
        
        modOut <- NULL

        while (length(lowSHAPcols)) {
          ## TODO: test: go back to previous model if AUC decreases after removing features
          modOut2 <- do.call(xgboost, c(list(x = datPreds[allDataIDs]
                             , y = dat[[colnamesResp]][allDataIDs]
                             , interaction_constraints = interaction_constraints
                             , nthread = nthreads
                             ## rows of `x`, not of `dat`; xgboost excludes them from fitting
                             , eval_set = match(esIDs, allDataIDs)
                             , monitor_training = TRUE
                             , eval_metric = eval_metric
                             , early_stopping_rounds = 100
                             , max_depth = params$max_depth   ## improved fit.
                             ## a ceiling well above the tuned rounds: early stopping (on the fold's own held-out
                             ## plots) decides when to stop, not the tuning grid
                             , nrounds = max(as.integer(params$nrounds), maxRounds)
                             , learning_rate = params$eta
                             , min_split_loss = params$gamma
                             , min_child_weight = params$min_child_weight
                             , colsample_bytree = params$colsample_bytree
          ), objArgs))
          
          if (is.null(modOut)) {
            modOut <- modOut2
            RMSEout <- tail(attr(modOut, "evaluation_log"), 1)$train_rmse
          }

          ## get last RMSE
          RMSEout2 <- tail(attr(modOut2, "evaluation_log"), 1)$train_rmse
          if (RMSEout2 < RMSEout) {
            message("AUC decreased after removing features.\n",
                    "  The previous model will be retained, instead")
          } else {
            modOut <- modOut2
          }
          RMSEout <- RMSEout2
          
          ## calculate predictions and residuals
          valData <- datPreds[testIDs,]
          valData <- cbind(valData,
                           obs =  dat[[colnamesResp]][testIDs],
                           pred = predict(modOut, datPreds[testIDs, ]))
          valData[, resid := pred - obs]
          
          ## Feature selection -- remove features (variables) with low SHAP values
          ## based on a quantile threshold
          shap_values <- shap.values(modOut, datPreds) |>
            Cache(cachePath = cachePath, 
                  omitArgs = formalArgs(shap.values),
                  .functionName = .functionNameHelper("shap.values", "xgboost", kFold),
                  .cacheExtra = c(dig, dig2, cols2keep),
                  userTags = c("gmcsDataPrep", "xgboostFit", "shap"))
          meanSHAP <- shap_values$mean_shap_score
          
          if (calcThresh) {
            SHAPthresh <- quantile(meanSHAP, prob = SHAPthresh)
            calcThresh <- FALSE ## we only calculate the threshold once
          }
          
          lowSHAPcols <- names(which(meanSHAP < SHAPthresh))
          if (length(lowSHAPcols)) {
            cols2keep <- setdiff(colnames(datPreds), lowSHAPcols)
            datPreds <- datPreds[, ..cols2keep]
            
            message("Removing features with SHAP < ", SHAPthresh, ":\n",
                    paste(lowSHAPcols, collapse = ", "))
          }
          
        }
        
        ## more outputs
        shapContrib <- shap_values$shap_score
        shapContrib <- shapContrib[, -"(Intercept)"]
        shap_long <- shap.prep(shap_contrib = shapContrib, X_train = datPreds) |>
          Cache(cachePath = cachePath,
                omitArgs = formalArgs(shap.prep),
                .functionName = .functionNameHelper("shap.prep", kFold),
                .cacheExtra = c(dig, dig2, cols2keep),
                userTags = c("gmcsDataPrep", "xgboostFit", "shap"))

        list(valData = valData,
             mod = modOut,
             shap_values = shap_values,
             shap_long = shap_long)
      })
  )
  
  return(mm)
}

#' Tune XGBoost parameters with `caret`
#'
#' Tuning is done in 3 steps.
#' Step 1. Tune learning rate (called `learning_rate` in `xgboost`
#' and `eta` in `caret`)
#' Step 2. Take the best learning rate and tune all other parameters
#' (from those passed to `xgboost` by `[caret::train()]`) except
#' `rnounds` and `sample` (which is always kept as 1).
#' Step 3. Take the best parameters values from Steps 1 and 2 and tune
#' `nrounds`.
#'
#' @returns a data.frame of best parameter values.
#'
#' @inheritParams runXGBOOST
#' @importFrom reproducible Cache
.tunexgboost <- function(dig, dat, colnamesResp, figDir, cachePath, nthreads = 1L, groups = NULL,
                         objArgs = list()) {
  ## needs caret with xgboost 3.x support (topepo/caret#1543, which fixed #1412): on GitHub, not
  ## yet on CRAN
  savePlot <- FALSE
  if (!is.null(figDir)) {
    dir.create(figDir, showWarnings = FALSE, recursive = TRUE)
    savePlot <- TRUE
  }
  
  colnamesPred <- setdiff(colnames(dat), colnamesResp)

  ## all three steps fit with the same objective as the fold models (`objArgs`), and choose settings by the
  ## matching loss: Tweedie deviance for reg:tweedie, RMSE otherwise
  tweedieP <- if (identical(objArgs$objective, "reg:tweedie")) {
    if (is.null(objArgs$tweedie_variance_power)) 1.5 else objArgs$tweedie_variance_power
  } else NULL
  tuneMetric <- if (is.null(tweedieP)) "RMSE" else "TweedieDeviance"
  summaryFun <- if (is.null(tweedieP)) caret::defaultSummary else function(data, lev = NULL, model = NULL) {
    c(TweedieDeviance = .tweedieDeviance(data$obs, data$pred, tweedieP),
      caret::defaultSummary(data, lev, model))
  }
  train <- function(grid) do.call(caret::train, c(list(
    x = as.data.frame(dat[, ..colnamesPred]),
    y = dat[[colnamesResp]],
    trControl = xgb_trcontrol,
    tuneGrid = grid,
    method = "xgbTree",
    metric = tuneMetric,
    maximize = FALSE,
    nthread = nthreads
  ), objArgs))
  
  ## Step 1. tune learning rate.
  ## eta = learning rate.
  param_grid1 <- data.frame(nrounds = 300,
                            eta = seq(0.01, 0.2, by =  0.005),
                            ## defaults in xgboost:
                            max_depth = 6,
                            gamma = 0,
                            colsample_bytree = 1,
                            min_child_weight = 1,
                            subsample = 1)
  
  xgb_trcontrol <- caret::trainControl(
    method = "cv",
    number = 5,
    ## grouped folds, so tuning is not rewarded for fitting plots it is then scored on
    index = if (is.null(groups)) NULL else caret::groupKFold(groups, k = 5),
    verboseIter = TRUE,
    returnData = FALSE,
    returnResamp = "final",
    ## threads are set via `nthread` (passed to xgboost); a foreach backend on top would nest parallelism
    allowParallel = FALSE,
    savePredictions = "final",
    summaryFunction = summaryFun
  )
  message(cyan("Tuning learning rate (", tuneMetric, ")..."))
  st <- system.time(xgb_tuned <- train(param_grid1))
  
  paramsF <- xgb_tuned$bestTune
  message(cyan("Finished in", st[["elapsed"]], "sec."))
  
  ## save tuning output
  if (savePlot) {
    png(file.path(figDir, paste0(colnamesResp, "_tuning_learningRate.png")), height = 4, width = 6,
        units = "in", res = 300)
    lattice::trellis.par.set(caret::caretTheme())
    print(plot(xgb_tuned))
    dev.off()
  }
  
  ## Step 2. fix best learning rate and vary the rest
  param_grid2 <- expand.grid(nrounds = 200,
                             max_depth = c(1:10),
                             eta = paramsF$eta,
                             gamma = c(0, 0.1, 1, 2),#, 5, 10), ## tested with more initially, but not necessary
                             colsample_bytree = c(0.1, 0.5, 1),
                             min_child_weight = c(0, 1, 2, 5),
                             subsample = 1)
  
  ## tune other parameters
  for (i in 1:3) gc(reset = TRUE)
  message(cyan("Tuning remaining XGBoost parameters..."))
  st <- system.time(xgb_tuned <- train(param_grid2))
  
  paramsF <- xgb_tuned$bestTune
  message(cyan("Finished in", st[["elapsed"]], "sec."))   ## about 4hrs
  
  ## save tuning output
  if (savePlot) {
    png(file.path(figDir, paste0(colnamesResp, "_tuning_all.png")), height = 12, width = 12,
        units = "in", res = 300)
    lattice::trellis.par.set(caret::caretTheme())
    print(plot(xgb_tuned))
    dev.off()
  }
  
  ## Step 3. vary only no. rounds (finer at the low end, where Tweedie had stopped at the smallest option)
  param_grid3 <- expand.grid(nrounds = c(100, 150, 200, 300, 500, 1000, 1500, 2000),
                             max_depth = paramsF$max_depth,
                             eta = paramsF$eta,
                             gamma = paramsF$gamma,
                             colsample_bytree = paramsF$colsample_bytree,
                             min_child_weight = paramsF$min_child_weight,
                             subsample = 1)
  
  ## tune other parameters
  for (i in 1:3) gc(reset = TRUE)
  message(cyan("Tuning no. rounds (trees)..."))
  st <- system.time(xgb_tuned <- train(param_grid3))
  
  paramsF <- xgb_tuned$bestTune
  message(cyan("Finished in", st[["elapsed"]], "sec."))
  message(cyan("Best parameters:"))
  message(cyan(paste0(capture.output(paramsF), collapse = "\n")))
  
  ## save tuning output
  if (savePlot) {
    png(file.path(figDir, paste0(colnamesResp, "_tuning_nrounds.png")), height = 4, width = 6,
        units = "in", res = 300)
    lattice::trellis.par.set(caret::caretTheme())
    print(plot(xgb_tuned))
    dev.off()
  }
  
  for (i in 1:3) gc(reset = TRUE)
  return(paramsF)
}

#' Mean Tweedie deviance
#'
#' The loss a Tweedie model minimises; used to tune Tweedie models (caret) and to compare models on
#' zero-inflated, right-skewed responses such as mortality. Predictions are floored at a small positive value,
#' as the deviance is undefined at 0.
#'
#' @param y observations (>= 0).
#' @param mu predictions.
#' @param p variance power (1 < p < 2).
#' @param floor smallest prediction used.
#' @return numeric, the mean unit deviance.
#' @keywords internal
.tweedieDeviance <- function(y, mu, p = 1.5, floor = 1e-6) {
  mu <- pmax(mu, floor)
  mean(2 * (ifelse(y > 0, y^(2 - p) / ((1 - p) * (2 - p)), 0) - y * mu^(1 - p) / (1 - p) + mu^(2 - p) / (2 - p)))
}

#' Cores available for `xgboost`'s threads
#'
#' `parallelly::availableCores()` with its "connections" constraint: it follows `mc.cores` /
#' `MC_CORES` and cgroup or job-scheduler limits, and never exceeds R's free connections (about 125
#' by default), which a machine with more cores than that would otherwise do.
#'
#' @return an integer >= 1.
#' @importFrom parallelly availableCores
#' @keywords internal
.availableThreads <- function() {
  as.integer(parallelly::availableCores(constraints = "connections"))
}

#' Default number of threads for `xgboost`
#'
#' `xgboost` uses every core unless told otherwise. This uses a fraction of the cores that are
#' currently free (available cores, see `.availableThreads()`, less the current 1-minute load), so
#' that other users or processes sharing the machine are not starved. Where the load is unknown
#' (e.g., Windows), one core is assumed to be busy.
#'
#' @param fraction fraction of the currently free cores to use.
#' @return an integer >= 1.
#' @keywords internal
.defaultThreads <- function(fraction = 0.5) {
  avail <- .availableThreads()
  load1 <- suppressWarnings(tryCatch(
    as.numeric(strsplit(readLines("/proc/loadavg", n = 1L), " ")[[1]][1]),
    error = function(e) NA_real_))
  busy <- if (is.na(load1)) 1 else ceiling(load1)
  max(1L, as.integer(floor((avail - busy) * fraction)))
}

#' Resolve the `nthreads` parameter
#'
#' @param nthreads `NULL`/`NA` for the default (see `.defaultThreads()`), or a number of threads;
#'   a number above the cores available (see `.availableThreads()`) is reduced to it.
#' @return an integer >= 1.
#' @keywords internal
.resolveThreads <- function(nthreads = NULL) {
  if (is.null(nthreads) || length(nthreads) != 1L || is.na(nthreads)) {
    nthreads <- .defaultThreads()
    message("gmcsDataPrep: using ", nthreads, " thread(s) for xgboost (default; set the `nthreads` parameter to change)")
  } else {
    nthreads <- max(1L, as.integer(nthreads))
    avail <- .availableThreads()
    if (nthreads > avail) {
      message("gmcsDataPrep: nthreads (", nthreads, ") is more than the cores available (", avail,
              "); using ", avail)
      nthreads <- avail
    }
  }
  nthreads
}

.functionNameHelper <- function(..., sep = "_") {
  paste(..., sep = sep)
}

# shap.plot.dependence(data_long = growthMod_kfold$Fold1$shap_long,
#                      x = 'psp_sppPinu_con',
#                      y = 'MAT',
#                      dilute = 0) +
#   ggtitle("SHAP for pine | DD_O")

