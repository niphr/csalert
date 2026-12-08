# growth_rate_delays_v1() and growth_rate_shift_v1(): align growth-rate
# series of several indicators in time before growth_rate_meta_v1() pools
# them. Ported from the nordic trend analysis (ccf_fine_grid,
# ccf_peak_delays and shift_fractional in Functions_indicators.R). Everything
# here works on whole week indices from .grm_time_index(); a delay is in
# weeks and may be fractional.

#' Estimate the delay of each indicator against a reference
#'
#' @description
#' Estimates how many weeks each indicator's growth rate leads or lags a
#' reference indicator: the lag at the peak of the cross-correlation of the
#' two series, on a fine grid of lags. Pass the result to
#' [growth_rate_shift_v1()], and the shifted series to
#' [growth_rate_meta_v1()].
#'
#' @details
#' The reference stays on its own weeks. The other series is interpolated
#' linearly at each lag, so only one of the two series is smoothed. The
#' interpolation runs only between neighbouring weeks: across a gap in a
#' series the value is `NA`, not a line drawn over the gap.
#'
#' Every lag uses the same weeks: those where the interpolated value exists
#' at all lags. Otherwise the sample would change from lag to lag (an exact
#' week needs one neighbour, a fractional one two), and an edge week with an
#' extreme growth rate dropping in or out would make the curve jump.
#'
#' `near_lo` and `near_hi` bound the lags whose correlation is within `tol`
#' of the peak. They are not a confidence interval. They show how flat the
#' peak is, that is how sharply the data pin the delay down.
#'
#' The function uses the point estimates only. Estimating the delays inside
#' the stan model of [growth_rate_meta_v1()] was tried in the nordic trend
#' analysis and dropped: where the cross-correlation is flat the posterior has
#' several modes that the chains do not mix between, while the pooled growth
#' rate barely depends on which mode is chosen.
#' @inheritParams growth_rate_meta_v1
#' @param ref The value of `group_col` of the reference indicator. It gets
#'   delay 0.
#' @param lags The lags to try, in weeks. Positive means that the indicator
#'   leads the reference.
#' @param window `NULL`, or the first and last week of the reference to use,
#'   in the type of `time_col`, for example one season. The other indicators
#'   are still read over their whole length, so a window loses no weeks at
#'   its edges.
#' @param tol The drop from the peak correlation that bounds `near_lo` and
#'   `near_hi`.
#' @returns A data.table with one row per series and indicator other than
#'   `ref`: the `id_cols`, `group_col`, `ref`, `delay` (weeks, positive =
#'   leads `ref`), `peak_cor`, `near_lo`, `near_hi`, and `n_weeks`, the number
#'   of reference weeks in the correlation. An indicator with fewer than 3
#'   such weeks gets `NA`.
#' @seealso [growth_rate_shift_v1()], [growth_rate_meta_v1()]
#' @examples
#' wk <- 1:100
#' r <- function(t) 0.3 * sin(t / 8)
#' d <- data.table::data.table(
#'   indicator = rep(c("cases", "admissions"), each = 100),
#'   week = c(wk, wk),
#'   r = c(r(wk + 1.5), r(wk)),
#'   r_se = 0.03
#' )
#' dl <- growth_rate_delays_v1(d, time_col = "week", ref = "admissions")
#' dl
#' shifted <- growth_rate_shift_v1(d, dl, time_col = "week")
#' growth_rate_meta_v1(shifted, time_col = "week", se = "r_se")
#' @export
growth_rate_delays_v1 <- function(
  x,
  id_cols = NULL,
  group_col = "indicator",
  time_col = "isoyearweek",
  estimate = "r",
  ref,
  lags = seq(-4, 4, by = 0.01),
  window = NULL,
  tol = 0.01
) {
  if (!is.numeric(lags) || !length(lags) || anyNA(lags)) {
    stop("`lags` must be numbers", call. = FALSE)
  }
  if (!is.numeric(tol) || length(tol) != 1L || is.na(tol) || tol < 0) {
    stop("`tol` must be one number of at least 0", call. = FALSE)
  }
  if (!is.null(window) && length(window) != 2L) {
    stop("`window` must be NULL or two weeks", call. = FALSE)
  }
  a <- .gra_prepare(x, id_cols, group_col, time_col, estimate, window)
  if (!is.character(ref) || length(ref) != 1L || !ref %in% a$obs$.grm_group) {
    stop("`ref` must be one value of `", group_col, "`", call. = FALSE)
  }
  lags <- sort(unique(lags))

  out <- data.table::rbindlist(lapply(
    split(a$obs, by = ".grm_series", sorted = FALSE),
    function(s) {
      h <- s[s$.grm_group == ref]
      if (!is.null(a$window)) {
        h <- h[h$.grm_w >= a$window[1] & h$.grm_w <= a$window[2]]
      }
      groups <- setdiff(unique(s$.grm_group), ref)
      res <- data.table::rbindlist(lapply(groups, function(g) {
        o <- s[s$.grm_group == g]
        return(.gra_peak(.gra_ccf(h, o, lags), lags, tol))
      }))
      if (!nrow(res)) {
        return(NULL)
      }
      res[, (group_col) := groups]
      data.table::set(res, j = "ref", value = ref)
      if (length(id_cols)) {
        res[, (id_cols) := s[1L, id_cols, with = FALSE]]
      }
      return(res)
    }
  ))
  if (!nrow(out)) {
    stop("no indicator other than `ref` in `x`", call. = FALSE)
  }
  data.table::setcolorder(
    out,
    c(id_cols, group_col, "ref", "delay", "peak_cor", "near_lo", "near_hi", "n_weeks")
  )
  return(out[])
}

#' Shift growth-rate series by their delays
#'
#' @description
#' Moves each indicator's series by its delay onto the weekly grid, so that
#' the indicators line up in time for [growth_rate_meta_v1()]. The value in
#' week `t` is the series at `t - delay`, interpolated linearly between
#' neighbouring weeks.
#'
#' @details
#' The interpolation runs only between neighbouring weeks, so a gap in a
#' series stays a gap. Each series runs from its first to its last shifted
#' value. When `delays` has the column `ref`, as the output of
#' [growth_rate_delays_v1()] has, no row comes before the first week of the
#' reference: a negative delay would otherwise reach back past the series
#' everything is aligned to.
#'
#' Standard errors and interval limits are interpolated as the estimate is.
#' The shifted series carry no extra uncertainty for the delay.
#'
#' **The time axis.** With `anchor = "ref"`, the shifted series are on the
#' time of the reference indicator. In real time the shifted series end at
#' different weeks: a leading indicator ends later than the reference, a
#' lagging one earlier. With `anchor = "last"`, every delay is taken relative
#' to the indicator whose shifted series ends last, so that indicator keeps its
#' own weeks: the pooled growth rate then ends on the week where that
#' indicator's last estimate actually is, and the other indicators line up to
#' it. The delays between the indicators are the same either way.
#' @inheritParams growth_rate_meta_v1
#' @param delays A data.table with the columns `group_col` and `delay` (weeks,
#'   positive = leads the reference), and the `id_cols` when there are any.
#'   An indicator not in `delays` keeps delay 0. Usually the output of
#'   [growth_rate_delays_v1()]; it may also be written by hand.
#' @param cols The columns to shift. The first is the estimate: a row where it
#'   is missing after the shift is left out.
#' @param anchor `"ref"` to keep the time of the reference, or `"last"` to
#'   keep the time of the indicator that ends last after the shift. See
#'   Details.
#' @returns A data.table with the `id_cols`, `group_col`, `time_col`, `cols`
#'   and `delay`, the shift applied, one row per series, indicator and shifted
#'   week. With `anchor = "last"`, the attribute `anchor` names the indicator
#'   that kept its weeks, per series.
#' @seealso [growth_rate_delays_v1()], [growth_rate_meta_v1()]
#' @inherit growth_rate_delays_v1 examples
#' @export
growth_rate_shift_v1 <- function(
  x,
  delays,
  id_cols = NULL,
  group_col = "indicator",
  time_col = "isoyearweek",
  cols = c("r", "r_se"),
  anchor = c("ref", "last")
) {
  .grm_group <- .grm_w <- .grm_series <- delay <- NULL
  anchor <- match.arg(anchor)
  if (!is.character(cols) || !length(cols) || !all(cols %in% names(x))) {
    stop("`cols` must name columns of `x`", call. = FALSE)
  }
  if (!data.table::is.data.table(delays) && !is.data.frame(delays)) {
    stop("`delays` must be a data.table", call. = FALSE)
  }
  delays <- data.table::as.data.table(delays)
  need <- c(id_cols, group_col, "delay")
  if (!all(need %in% names(delays))) {
    stop(
      "`delays` must have the columns ",
      paste0("'", need, "'", collapse = ", "),
      call. = FALSE
    )
  }
  if (!is.numeric(delays$delay)) {
    stop("`delays$delay` must be numeric", call. = FALSE)
  }
  if (anyDuplicated(delays[, c(id_cols, group_col), with = FALSE])) {
    stop("`delays` has more than one delay for an indicator", call. = FALSE)
  }
  a <- .gra_prepare(x, id_cols, group_col, time_col, cols[1], NULL)
  d <- data.table::as.data.table(x)
  vals <- lapply(cols, function(v) as.numeric(d[[v]][a$obs$.grm_row]))
  names(vals) <- cols

  dl <- data.table::copy(delays)
  dl[, .grm_group := as.character(dl[[group_col]])]
  if (length(id_cols)) {
    dl[, .grm_series := do.call(paste, c(.SD, sep = "\037")), .SDcols = id_cols]
  } else {
    dl[, .grm_series := "all"]
  }

  anchors <- list()
  out <- data.table::rbindlist(lapply(
    split(cbind(a$obs, data.table::as.data.table(vals)), by = ".grm_series", sorted = FALSE),
    function(s) {
      ks <- s$.grm_series[1]
      ds <- dl[dl$.grm_series == ks]
      groups <- unique(s$.grm_group)
      dvec <- vapply(groups, function(g) {
        dg <- ds$delay[ds$.grm_group == g]
        return(if (length(dg) && !is.na(dg)) dg else 0)
      }, numeric(1))
      if (anchor == "last") {
        ends <- vapply(groups, function(g) max(s$.grm_w[s$.grm_group == g]), numeric(1)) + dvec
        last <- groups[which.max(ends)]
        dvec <- dvec - dvec[[last]]
        anchors[[ks]] <<- last
      }
      shift_max <- ceiling(max(abs(c(dvec, 0)))) + 1L
      grid <- seq.int(min(s$.grm_w) - shift_max, max(s$.grm_w) + shift_max)
      res <- data.table::rbindlist(lapply(unique(s$.grm_group), function(g) {
        o <- s[s$.grm_group == g]
        dg <- dvec[[g]]
        v <- vapply(
          cols,
          function(cl) .gra_interp(o$.grm_w + dg, o[[cl]], grid),
          numeric(length(grid))
        )
        v <- matrix(v, length(grid), length(cols), dimnames = list(NULL, cols))
        have <- which(!is.na(v[, 1]))
        if (!length(have)) {
          return(NULL)
        }
        rows <- min(have):max(have)
        r <- data.table::data.table(.grm_group = g, .grm_w = grid[rows])
        r[, (cols) := data.table::as.data.table(v[rows, , drop = FALSE])]
        r[, delay := dg]
        return(r)
      }))
      if ("ref" %in% names(ds) && nrow(ds) && !is.na(ds$ref[1])) {
        ref_w <- res$.grm_w[res$.grm_group == ds$ref[1]]
        if (length(ref_w)) {
          res <- res[res$.grm_w >= min(ref_w)]
        }
      }
      if (length(id_cols)) {
        res[, (id_cols) := s[1L, id_cols, with = FALSE]]
      }
      return(res)
    }
  ))
  out <- out[!is.na(out[[cols[1]]])]
  out[, (time_col) := a$back(out$.grm_w)]
  data.table::setnames(out, ".grm_group", group_col)
  out[, .grm_w := NULL]
  data.table::setcolorder(out, c(id_cols, group_col, time_col, cols, "delay"))
  out <- out[]
  if (anchor == "last") {
    an <- unlist(anchors)
    names(an) <- gsub("\037", ", ", names(an))
    data.table::setattr(out, "anchor", an)
  }
  return(out)
}

# Check `x` and give one row per finite estimate: .grm_row, .grm_series,
# .grm_group, .grm_w and .grm_y. `window`, if any, is converted to week
# indices on the same origin.
.gra_prepare <- function(x, id_cols, group_col, time_col, estimate, window) {
  .grm_series <- NULL
  if (!is.data.frame(x)) {
    stop("`x` must be a data.table or data.frame", call. = FALSE)
  }
  d <- data.table::as.data.table(x)
  for (v in c(group_col, time_col, estimate)) {
    if (!is.character(v) || length(v) != 1L || !v %in% names(d)) {
      stop("`", v, "` must name one column of `x`", call. = FALSE)
    }
  }
  if (!is.null(id_cols) && (!is.character(id_cols) || !all(id_cols %in% names(d)))) {
    stop("`id_cols` must be NULL or name columns of `x`", call. = FALSE)
  }
  tv <- d[[time_col]]
  if (!is.null(window)) {
    tv <- c(tv, window)
  }
  tm <- .grm_time_index(tv, time_col)
  n <- nrow(d)
  obs <- data.table::data.table(
    .grm_row = seq_len(n),
    .grm_group = as.character(d[[group_col]]),
    .grm_w = tm$w[seq_len(n)],
    .grm_y = as.numeric(d[[estimate]])
  )
  if (length(id_cols)) {
    obs[, (id_cols) := d[, id_cols, with = FALSE]]
    obs[, .grm_series := do.call(paste, c(.SD, sep = "\037")), .SDcols = id_cols]
  } else {
    obs[, .grm_series := "all"]
  }
  obs <- obs[is.finite(obs$.grm_y) & !is.na(obs$.grm_w)]
  if (anyDuplicated(obs[, c(".grm_series", ".grm_group", ".grm_w")])) {
    stop("more than one estimate for an indicator in one week", call. = FALSE)
  }
  data.table::setorderv(obs, c(".grm_series", ".grm_group", ".grm_w"))
  return(list(
    obs = obs,
    back = tm$back,
    window = if (!is.null(window)) sort(tm$w[n + 1:2])
  ))
}

# Linear interpolation of a weekly series (weeks `w`, values `y`) at `xout`,
# only between neighbouring weeks: NA across a gap and outside the series.
.gra_interp <- function(w, y, xout) {
  ok <- !is.na(y)
  w <- w[ok]
  y <- y[ok]
  if (length(w) < 1L) {
    return(rep(NA_real_, length(xout)))
  }
  o <- order(w)
  w <- w[o]
  y <- y[o]
  if (length(w) == 1L) {
    out <- rep(NA_real_, length(xout))
    out[abs(xout - w) < 1e-9] <- y
    return(out)
  }
  out <- stats::approx(w, y, xout = xout)$y
  i <- findInterval(xout, w)
  exact <- i >= 1L & abs(w[pmax(i, 1L)] - xout) < 1e-9
  span <- w[pmin(i + 1L, length(w))] - w[pmax(i, 1L)]
  out[!exact & !(i >= 1L & i < length(w) & span <= 1 + 1e-9)] <- NA_real_
  return(out)
}

# The correlation of the reference `h` with the series `o` at each lag, over
# the reference weeks where `o` has an interpolated value at every lag.
.gra_ccf <- function(h, o, lags) {
  Y <- vapply(
    lags,
    function(l) .gra_interp(o$.grm_w + l, o$.grm_y, h$.grm_w),
    numeric(nrow(h))
  )
  Y <- matrix(Y, nrow(h), length(lags))
  ok <- rowSums(is.na(Y)) == 0L
  if (sum(ok) < 3L) {
    return(list(cor = rep(NA_real_, length(lags)), n = sum(ok)))
  }
  cc <- suppressWarnings(stats::cor(h$.grm_y[ok], Y[ok, , drop = FALSE]))
  return(list(cor = as.numeric(cc), n = sum(ok)))
}

# The peak of a cross-correlation, and the lags within `tol` of it.
.gra_peak <- function(cc, lags, tol) {
  if (all(is.na(cc$cor))) {
    return(data.table::data.table(
      delay = NA_real_, peak_cor = NA_real_, near_lo = NA_real_,
      near_hi = NA_real_, n_weeks = cc$n
    ))
  }
  top <- max(cc$cor, na.rm = TRUE)
  near <- lags[!is.na(cc$cor) & cc$cor >= top - tol]
  return(data.table::data.table(
    delay = lags[which.max(cc$cor)],
    peak_cor = top,
    near_lo = min(near),
    near_hi = max(near),
    n_weeks = cc$n
  ))
}
