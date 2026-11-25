## Selecting PSPs by climatic similarity to the study area, rather than by geography.
##
## The target climate comes from the study area's own climate normals (canClimateData), not from the
## plots inside it: parts of a study area may have no plots, yet be represented by plots elsewhere.

#' Sample the study area's climate normals
#'
#' @param normals a named list of single-layer `SpatRaster`s, one per variable (e.g. canClimateData's
#'   `historicalClimateRasters` entries `MAT_normal`, ...), on a common grid.
#' @param vars climate variables to use; `normals` must contain `paste0(vars, "_normal")`.
#' @param mask optional `SpatRaster` on the same grid; only cells with a value > 0 are used (e.g. forest).
#' @param nSample number of cells to sample (a regular sample, so the result is reproducible).
#' @return a `data.table` with one column per variable and one row per sampled cell (no `NA`s).
#' @keywords internal
.studyAreaClimate <- function(normals, vars, mask = NULL, nSample = 5000) {
  nm <- paste0(vars, "_normal")
  missing <- setdiff(nm, names(normals))
  if (length(missing))
    stop("climate normals missing for PSP climate matching: ", paste(missing, collapse = ", "),
         ". Add them to `climateVariables` (as historical normals) so canClimateData provides them.")
  r <- terra::rast(lapply(normals[nm], function(x) x[[1]]))
  names(r) <- vars
  if (!is.null(mask)) {
    m <- if (terra::nlyr(mask) > 1) sum(mask, na.rm = TRUE) else mask
    r <- terra::mask(r, m > 0, maskvalues = c(0, NA))
  }
  s <- terra::spatSample(r, size = nSample, method = "regular", na.rm = TRUE, as.df = TRUE)
  s <- data.table::as.data.table(s)[stats::complete.cases(s)]
  if (!nrow(s)) stop("no study area cells with climate values for PSP climate matching")
  s
}

#' Climate normals of each PSP plot
#'
#' @param PSPclimData annual ClimateNA values per plot (`OrigPlotID1`, `Year`, and the variables).
#' @param vars climate variables.
#' @param climateNormal the years of the normal period, e.g. `1991:2020`.
#' @return a `data.table` with `OrigPlotID1` and the mean of each variable over the normal period.
#' @keywords internal
.plotClimateNormals <- function(PSPclimData, vars, climateNormal) {
  d <- PSPclimData[Year >= min(climateNormal) & Year <= max(climateNormal), c("OrigPlotID1", vars), with = FALSE]
  d <- d[, lapply(.SD, mean), by = OrigPlotID1, .SDcols = vars]
  d[stats::complete.cases(d)]
}

#' Distance from each plot's climate to the nearest study area climate
#'
#' Variables are standardised by the study area's standard deviation, so the distance is in units of
#' the study area's own climatic variability (1 = one SD away on one variable, or less on several).
#'
#' @param plotNormals output of `.plotClimateNormals()`.
#' @param target output of `.studyAreaClimate()`.
#' @param block number of plots per block (limits memory).
#' @return `plotNormals` with a column `climDist`.
#' @keywords internal
.climateDistance <- function(plotNormals, target, block = 500) {
  vars <- names(target)
  mu <- colMeans(target)
  s <- vapply(target, stats::sd, numeric(1))
  s[!is.finite(s) | s == 0] <- 1
  z <- function(d) sweep(sweep(as.matrix(d[, vars, with = FALSE]), 2, mu), 2, s, "/")
  P <- z(plotNormals)
  S <- z(target)
  sS <- rowSums(S^2)
  idx <- split(seq_len(nrow(P)), ceiling(seq_len(nrow(P)) / block))
  d <- unlist(lapply(idx, function(i) {
    Pi <- P[i, , drop = FALSE]
    d2 <- outer(rowSums(Pi^2), sS, "+") - 2 * Pi %*% t(S)
    sqrt(pmax(apply(d2, 1, min), 0))
  }), use.names = FALSE)
  out <- data.table::copy(plotNormals)
  out[, climDist := d]
  out[]
}

#' PSP plots climatically similar to the study area
#'
#' @inheritParams .studyAreaClimate
#' @inheritParams .plotClimateNormals
#' @param threshold maximum distance (see `.climateDistance()`).
#' @param minPlots minimum number of plots to select; if fewer are within `threshold`, the threshold
#'   is raised to the distance of the `minPlots`-th closest plot, with a warning.
#' @return a `data.table` of all plots with `OrigPlotID1`, the variables, `climDist` and `selected`;
#'   attribute `threshold` is the threshold used.
#' @keywords internal
climateMatchPSP <- function(PSPclimData, normals, vars, climateNormal, threshold = 1,
                            mask = NULL, nSample = 5000, minPlots = 0) {
  target <- .studyAreaClimate(normals, vars, mask = mask, nSample = nSample)
  d <- .climateDistance(.plotClimateNormals(PSPclimData, vars, climateNormal), target)
  nWithin <- sum(d$climDist <= threshold)
  if (nWithin < minPlots) {
    newThreshold <- sort(d$climDist)[min(minPlots, nrow(d))]
    warning("only ", nWithin, " PSPs are within ", threshold, " SD of the study area's climate; ",
            "using the ", min(minPlots, nrow(d)), " closest instead (up to ", round(newThreshold, 2), " SD)",
            call. = FALSE)
    threshold <- newThreshold
  }
  d[, selected := climDist <= threshold]
  data.table::setattr(d, "threshold", threshold)
  d[]
}
