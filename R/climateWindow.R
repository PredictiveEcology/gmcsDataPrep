#' The climate window: years of climate averaged for the growth and mortality predictions
#'
#' @param param the `climateWindow` parameter (`NA` to derive it).
#' @param periodLength remeasurement interval lengths (years) of the fitting data, or `NULL` if there is none
#'   (e.g. supplied models).
#' @param maxWindow largest window allowed: canClimateData provides this many years before the first simulation year.
#' @return an integer from 1 to `maxWindow`.
#' @keywords internal
.climateWindow <- function(param, periodLength, maxWindow = 10L) {
  if (!is.na(param)) {
    w <- as.integer(param)
  } else if (length(periodLength) && any(!is.na(periodLength))) {
    w <- as.integer(round(stats::median(periodLength, na.rm = TRUE)))
    message("gmcsDataPrep: climate window ", w, " years (median remeasurement interval of the fitting data)")
  } else {
    w <- 1L
  }
  if (w > maxWindow) {
    warning("gmcsDataPrep: climate window ", w, " is more than ", maxWindow, " years; using ", maxWindow,
            call. = FALSE)
    w <- maxWindow
  }
  max(1L, w)
}
