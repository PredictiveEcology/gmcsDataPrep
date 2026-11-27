## A holdout of PSPs near the study area: a small sample of local plots kept out of fitting, so models
## fitted to different plot sets (e.g. by ecozone vs. by climate) can be scored on the same local plots.

#' Choose the holdout plots
#'
#' @param PSPgis plot locations (`sf` or `SpatVector`) with `OrigPlotID1`.
#' @param studyArea the study area (any spatial class `terra::vect()` accepts).
#' @param buffer distance (m) around the study area within which plots are eligible.
#' @param fraction fraction of the eligible plots to hold out.
#' @param seed random seed, so the same plots are held out in every run with the same inputs.
#' @return a character vector of `OrigPlotID1`, sorted.
#' @keywords internal
holdoutPlots <- function(PSPgis, studyArea, buffer = 50000, fraction = 0.1, seed = 2741) {
  if (fraction <= 0) return(character())
  asVect <- function(x) if (inherits(x, "SpatVector")) x else terra::vect(x)
  pts <- asVect(PSPgis)
  sa <- terra::project(asVect(studyArea), terra::crs(pts))
  near <- terra::is.related(pts, terra::buffer(sa, buffer), "intersects")
  ids <- sort(unique(pts$OrigPlotID1[near]))
  if (!length(ids)) {
    warning("no PSPs within ", buffer, " m of the study area; no holdout", call. = FALSE)
    return(character())
  }
  ## sample with a fixed seed, leaving the session's random numbers as they were
  if (exists(".Random.seed", envir = globalenv(), inherits = FALSE)) {
    old <- get(".Random.seed", envir = globalenv())
    on.exit(assign(".Random.seed", old, envir = globalenv()), add = TRUE)
  } else {
    on.exit(suppressWarnings(rm(".Random.seed", envir = globalenv())), add = TRUE)
  }
  set.seed(seed)
  sort(sample(ids, max(1L, round(fraction * length(ids)))))
}

#' Predict with the fold models, as LandR.CS does
#'
#' The mean of the fold models' predictions (on the model scale: log growth, or mortality).
#'
#' @param folds a fitted model list (output of `runXGBOOST()`).
#' @param newdata predictors, with the columns the models were fitted to (missing columns are set to 0,
#'   as in LandR.CS).
#' @return numeric vector.
#' @keywords internal
.ensemblePredict <- function(folds, newdata) {
  newdata <- data.table::copy(data.table::as.data.table(newdata))
  cols <- setdiff(names(folds[[1]]$valData), c("obs", "pred", "resid"))
  missing <- setdiff(cols, names(newdata))
  if (length(missing)) data.table::set(newdata, j = missing, value = 0)
  rowMeans(vapply(folds, function(f) stats::predict(f$mod, newdata[, ..cols]), numeric(nrow(newdata))))
}

#' Score fitted models on the holdout plots
#'
#' @param gcsModel,mcsModel fitted growth and mortality models.
#' @param holdData the holdout rows (model matrix: predictors, `logGrowth`, `mortality`).
#' @param plotIDs the holdout rows' plot ids.
#' @param nBoot bootstrap resamples of plots, for confidence intervals.
#' @return a `data.table` with `model`, `R2`, `RMSE`, the 95% bootstrap interval of R², and the numbers of
#'   plots and observations; attribute `predictions` has each row's plot, observed and predicted values.
#' @keywords internal
scoreHoldout <- function(gcsModel, mcsModel, holdData, plotIDs, nBoot = 500) {
  r2 <- function(o, p) 1 - sum((o - p)^2) / sum((o - mean(o))^2)
  res <- list(
    growth = data.table::data.table(obs = exp(holdData$logGrowth), pred = exp(.ensemblePredict(gcsModel, holdData))),
    mortality = data.table::data.table(obs = holdData$mortality, pred = .ensemblePredict(mcsModel, holdData)))
  plots <- unique(plotIDs)
  rows <- split(seq_along(plotIDs), plotIDs)
  if (exists(".Random.seed", envir = globalenv(), inherits = FALSE)) {
    old <- get(".Random.seed", envir = globalenv())
    on.exit(assign(".Random.seed", old, envir = globalenv()), add = TRUE)
  } else {
    on.exit(suppressWarnings(rm(".Random.seed", envir = globalenv())), add = TRUE)
  }
  set.seed(9131)
  out <- data.table::rbindlist(lapply(names(res), function(m) {
    d <- res[[m]]
    boot <- vapply(seq_len(nBoot), function(i) {
      idx <- unlist(rows[sample(plots, replace = TRUE)], use.names = FALSE)
      r2(d$obs[idx], d$pred[idx])
    }, numeric(1))
    data.table::data.table(model = m, R2 = r2(d$obs, d$pred), R2_lo = stats::quantile(boot, 0.025, names = FALSE),
                           R2_hi = stats::quantile(boot, 0.975, names = FALSE),
                           RMSE = sqrt(mean((d$obs - d$pred)^2)), nPlots = length(plots), nObs = nrow(d))
  }))
  preds <- data.table::rbindlist(lapply(names(res), function(m) res[[m]][, `:=`(model = m, OrigPlotID1 = plotIDs)]))
  data.table::setattr(out, "predictions", preds[, .(model, OrigPlotID1, obs, pred)])
  out
}
