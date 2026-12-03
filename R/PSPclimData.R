#' Standardise the PSP climate data from ClimateNA
#'
#' Handles both ClimateNA exports used so far: the older one (plot id in `id1`, a spare `id2`, missing climate
#' as -9999) and the current one (plot id already `OrigPlotID1`, missing climate as `NA`). Plots without
#' climate are dropped; they are usually plots whose coordinates fall outside ClimateNA's land surface.
#'
#' @param clim the ClimateNA output as a `data.table`.
#' @return `clim` with `OrigPlotID1`, without `id2`, and without rows whose `MAT` is missing.
#' @keywords internal
.cleanPSPclimData <- function(clim) {
  clim <- data.table::as.data.table(clim)
  if (!"OrigPlotID1" %in% names(clim)) {
    if (!"id1" %in% names(clim)) stop("PSP climate data has neither `OrigPlotID1` nor `id1`")
    data.table::setnames(clim, "id1", "OrigPlotID1")
  }
  if ("id2" %in% names(clim)) clim[, id2 := NULL]
  if (!"MAT" %in% names(clim)) stop("PSP climate data has no `MAT` column")
  ## missing climate: -9999 in older ClimateNA output, NA in newer
  clim[!is.na(MAT) & MAT != -9999]
}
