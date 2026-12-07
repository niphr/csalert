# growth_rate_meta_v1: pool growth-rate estimates from several indicators into
# one growth rate per week. Two backends share the input checks and the output
# of this file: a penalised spline with a random indicator effect
# (R/growth_rate_meta_spline.R), and a Bayesian random-walk model in Stan
# (R/growth_rate_meta_stan.R), ported from the nordic trend analysis.

.GRM_DEFAULT_PROBS <- c(0.025, 0.05, 0.1, 0.25, 0.5, 0.75, 0.9, 0.95, 0.975)

#' Pool growth rates from several indicators
#'
#' @description
#' Combines growth-rate estimates from several surveillance indicators of the
#' same epidemic (cases, test positivity, hospital admissions, wastewater, ...)
#' into one pooled growth rate per week, with the between-indicator
#' heterogeneity and I².
#'
#' The model of both methods is a random-effects meta-analysis over time:
#'
#' \deqn{\hat r_{gt} = r_t + u_{gt} + e_{gt}, \quad
#'       u_{gt} \sim N(0, \tau_t^2 / \lambda_{gt}), \quad
#'       e_{gt} \sim N(0, s_{gt}^2)}
#'
#' with \eqn{\hat r_{gt}} the estimate of indicator `g` in week `t`,
#' \eqn{s_{gt}} its standard error, \eqn{r_t} the pooled growth rate,
#' \eqn{\tau_t} the heterogeneity between indicators, and \eqn{\lambda_{gt}} a
#' Student-t weight, so that one outlying indicator-week pulls less on
#' \eqn{r_t}.
#'
#' @details
#' **`method = "spline"`** (the default) takes \eqn{r_t} to be a penalised
#' cubic regression spline in time, [mgcv::gam()] with REML smoothing, and the
#' variances \eqn{s_{gt}^2 + \tau^2 / \lambda_{gt}} as known weights (scale
#' 1). It alternates the spline fit with an EM step for the Student-t
#' indicator effects until the fit stops changing: the E-step takes the
#' conditional mean and variance of \eqn{u_{gt}} given the residual,
#' corrected for the leverage of the spline, and updates
#' \eqn{\lambda_{gt} = (\nu + 1) / (\nu + E[u_{gt}^2] / \tau^2)}; the M-step
#' sets \eqn{\tau^2} to the mean of \eqn{\lambda_{gt} E[u_{gt}^2]}, or, with
#' `tau = "smooth"`, to a smooth of it over time. The intervals are those of
#' the spline with \eqn{\tau^2} and \eqn{\lambda} held at their estimates,
#' so they leave out the uncertainty in them.
#' It takes about a second for 250 weeks of 6 indicators. `control` entries:
#' - `k`: basis dimension of the spline. Default: one per 3 weeks, at least 4.
#' - `tau`: `"constant"` (default), one \eqn{\tau} for the whole series, or
#'   `"smooth"`, a \eqn{\tau_t} that varies smoothly over time.
#' - `k_tau`: basis dimension of the smooth \eqn{\tau_t}. Default `k / 3`.
#' - `nu`: degrees of freedom of the Student-t weights. Default 3; `Inf`
#'   turns the weights off.
#' - `maxit`, `tol`: at most `maxit` (50) iterations, stopping when no fitted
#'   value moves more than `tol` (1e-6).
#'
#' **`method = "stan"`** fits the random-walk model of the nordic trend
#' analysis in Stan, through cmdstanr: \eqn{r_t} is an AR(1) random walk,
#' \eqn{\log \tau_t} varies by week around a common mean, and
#' \eqn{\lambda_{gt} \sim \mathrm{Gamma}(\nu/2, \nu/2)}. Indicator-weeks with
#' no estimate leave the likelihood. The model compiles on first use, into
#' `tools::R_user_dir("csalert", "cache")`. It needs the suggested package
#' cmdstanr and an installed CmdStan (`cmdstanr::install_cmdstan()`).
#' `control` entries: `chains` (4), `iter_warmup` (750), `iter_sampling`
#' (750), `parallel_chains` (`chains`), `adapt_delta` (0.9), `max_treedepth`
#' (12), `r_prior_sd` (0.3, the prior sd of the first week), `nu` (3),
#' `refresh` (0), and `keep_fit` (`FALSE`; `TRUE` keeps the CmdStan fits in
#' the attribute `fits`).
#'
#' Both methods return the pooled growth rate on every week from the first to
#' the last week with an estimate, also on weeks with none (`<name>_n` is then
#' 0). Each series of `id_cols` is pooled on its own, so pooling pooled
#' series, such as countries, is a second call.
#'
#' The function does not align the indicators in time. An indicator that lags
#' the epidemic, such as deaths, MUST be shifted before the call: estimate the
#' delays with [growth_rate_delays_v1()] and shift with
#' [growth_rate_shift_v1()].
#'
#' I² is \eqn{\tau_t^2 / (\tau_t^2 + \bar s_t^2)}, with \eqn{\bar s_t^2} the
#' geometric mean of the \eqn{s_{gt}^2} of the indicators of week `t`. With no
#' estimate in week `t` it is `NA`. A series with at most one indicator in
#' every week has \eqn{\tau = 0} and I² `NA` under the spline method.
#'
#' @param x A data.table (or data.frame) with one row per series, indicator
#'   and week.
#' @param id_cols `NULL` for one series, or the columns that define one series.
#' @param group_col The column that names the indicator.
#' @param time_col The column of the week: ISO weeks such as `"2023-01"`,
#'   Dates 7 days apart, or whole numbers.
#' @param estimate The column of the growth-rate estimate, per week on the log
#'   scale (the slope of a log-linear fit).
#' @param se The column of its standard error. Give either `se`, or `lower`
#'   and `upper`.
#' @param lower,upper The columns of a 95 percent interval of the estimate. The
#'   standard error is then `(upper - lower) / (2 * qnorm(0.975))`.
#' @param method `"spline"` or `"stan"`.
#' @param probs The probabilities of the quantile columns, on the 0.001 grid.
#' @param control A list of settings of the method. See Details.
#' @param name The start of the output column names.
#' @param seed `NULL`, or one whole number. The stan method needs one. The
#'   function puts back the random-number state of the caller.
#' @returns A data.table with one row per series and week: the `id_cols`,
#'   `time_col`, and
#'   - `<name>`: the median pooled growth rate.
#'   - `<name>_q02x5` and so on: its quantiles at `probs`.
#'   - `<name>_pinc`: P(the pooled growth rate is above 0).
#'   - `<name>_tau`: the heterogeneity \eqn{\tau_t} between indicators.
#'   - `<name>_i2`: I².
#'   - `<name>_n`: the number of indicators with an estimate.
#'
#'   Attributes: `diagnostics`, one row per series; `indicator_weights`, the
#'   residual and Student-t weight \eqn{\lambda} of each input row; and with
#'   the stan method and `keep_fit = TRUE`, `fits`.
#' @seealso [growth_rate_delays_v1()] and [growth_rate_shift_v1()] to align
#'   the indicators first, and [growth_rate_meta_input_v4()] to build `x` from
#'   [short_term_trend_v4()].
#' @examples
#' set.seed(1)
#' wk <- 1:40
#' r_true <- 0.3 * sin(wk / 6)
#' d <- data.table::rbindlist(lapply(c("cases", "admissions", "wastewater"),
#'   function(g) {
#'     data.table::data.table(
#'       indicator = g,
#'       week = wk,
#'       r = r_true + rnorm(40, 0, 0.05) + rnorm(40, 0, 0.04),
#'       r_se = 0.04
#'     )
#'   }))
#' res <- growth_rate_meta_v1(d, time_col = "week", se = "r_se")
#' res[, .(week, r_meta, r_meta_q02x5, r_meta_q97x5, r_meta_i2)]
#' @export
growth_rate_meta_v1 <- function(
  x,
  id_cols = NULL,
  group_col = "indicator",
  time_col = "isoyearweek",
  estimate = "r",
  se = NULL,
  lower = NULL,
  upper = NULL,
  method = c("spline", "stan"),
  probs = .GRM_DEFAULT_PROBS,
  control = list(),
  name = "r_meta",
  seed = NULL
) {
  method <- match.arg(method)
  if (!is.list(control)) {
    stop("`control` must be a list", call. = FALSE)
  }
  if (
    !is.numeric(probs) || !length(probs) || anyNA(probs) ||
      any(probs <= 0 | probs >= 1)
  ) {
    stop("`probs` must be probabilities strictly between 0 and 1", call. = FALSE)
  }
  if (!is.character(name) || length(name) != 1L || is.na(name) || !nzchar(name)) {
    stop("`name` must be one string", call. = FALSE)
  }
  nm <- .grm_names(name, probs)
  .v4_check_names(unlist(nm, use.names = FALSE))
  if (method == "stan" && is.null(seed)) {
    stop("method = \"stan\" needs a `seed`", call. = FALSE)
  }

  p <- .grm_prepare(x, id_cols, group_col, time_col, estimate, se, lower, upper)
  fit_one <- switch(
    method,
    spline = function(s) .grm_fit_spline(s, probs, control),
    stan = function(s) .grm_fit_stan(s, probs, control)
  )
  run <- function() {
    return(lapply(split(p$obs, by = ".grm_series", sorted = FALSE), fit_one))
  }
  fits <- if (is.null(seed)) run() else .v4_with_seed(seed, run())

  .grm_assemble(p, fits, nm, probs, method)
}

# The output names.
.grm_names <- function(name, probs) {
  return(list(
    est = name,
    q = paste0(name, "_", .v4_q_label(probs)),
    pinc = paste0(name, "_pinc"),
    tau = paste0(name, "_tau"),
    i2 = paste0(name, "_i2"),
    n = paste0(name, "_n")
  ))
}

# Check and normalise the input. Returns a list with `obs`, one row per usable
# estimate with the columns .grm_series, .grm_group, .grm_w (a whole week
# index), .grm_y and .grm_s2, the input row in .grm_row, and the id columns;
# plus what is needed to write the weeks back.
.grm_prepare <- function(
  x,
  id_cols,
  group_col,
  time_col,
  estimate,
  se,
  lower,
  upper
) {
  .grm_series <- .grm_y <- .grm_s2 <- .grm_w <- NULL
  if (!is.data.frame(x)) {
    stop("`x` must be a data.table or data.frame", call. = FALSE)
  }
  d <- data.table::as.data.table(x)
  one_col <- function(v, arg) {
    if (!is.character(v) || length(v) != 1L || !v %in% names(d)) {
      stop("`", arg, "` must name one column of `x`", call. = FALSE)
    }
  }
  one_col(group_col, "group_col")
  one_col(time_col, "time_col")
  one_col(estimate, "estimate")
  if (!is.null(id_cols) && (!is.character(id_cols) || !all(id_cols %in% names(d)))) {
    stop("`id_cols` must be NULL or name columns of `x`", call. = FALSE)
  }
  if (!is.null(se) == (!is.null(lower) || !is.null(upper))) {
    stop("give either `se`, or both `lower` and `upper`", call. = FALSE)
  }
  if (!is.null(se)) {
    one_col(se, "se")
    s <- as.numeric(d[[se]])
  } else {
    one_col(lower, "lower")
    one_col(upper, "upper")
    s <- (as.numeric(d[[upper]]) - as.numeric(d[[lower]])) /
      (2 * stats::qnorm(0.975))
  }
  y <- as.numeric(d[[estimate]])
  if (any(!is.na(s) & s < 0)) {
    stop("standard errors must not be negative", call. = FALSE)
  }

  tm <- .grm_time_index(d[[time_col]], time_col)
  obs <- data.table::data.table(
    .grm_row = seq_len(nrow(d)),
    .grm_group = as.character(d[[group_col]]),
    .grm_w = tm$w,
    .grm_y = y,
    # A standard error of 0 would give an infinite weight.
    .grm_s2 = pmax(s, 1e-6)^2
  )
  if (length(id_cols)) {
    obs[, (id_cols) := d[, id_cols, with = FALSE]]
    obs[, .grm_series := do.call(paste, c(.SD, sep = "\037")), .SDcols = id_cols]
  } else {
    obs[, .grm_series := "all"]
  }
  obs <- obs[is.finite(.grm_y) & is.finite(.grm_s2) & !is.na(.grm_w)]
  if (!nrow(obs)) {
    stop("`x` has no row with a finite estimate and standard error", call. = FALSE)
  }
  dup <- duplicated(obs[, c(".grm_series", ".grm_group", ".grm_w")])
  if (any(dup)) {
    stop(
      "more than one estimate for indicator '",
      obs$.grm_group[dup][1],
      "' in one week",
      call. = FALSE
    )
  }
  return(list(
    obs = obs,
    id_cols = id_cols,
    time_col = time_col,
    back = tm$back
  ))
}

# A whole week index of each time value, and a function that writes an index
# back in the type of the input.
.grm_time_index <- function(v, time_col) {
  if (is.character(v) || is.factor(v)) {
    v <- as.character(v)
    monday <- .v4_isoyearweek_week_start(v)
    bad <- !is.na(v) & is.na(monday)
    if (any(bad)) {
      stop(
        "`", time_col, "` must hold ISO weeks, such as '2023-01'. Not one: '",
        v[bad][1], "'",
        call. = FALSE
      )
    }
    d0 <- min(monday, na.rm = TRUE)
    return(list(
      w = as.integer(round(as.numeric(monday - d0) / 7)),
      back = function(w) {
        return(format(d0 + 7 * w, "%G-%V"))
      }
    ))
  }
  if (inherits(v, "Date")) {
    d0 <- min(v, na.rm = TRUE)
    gap <- as.numeric(v - d0)
    if (any(!is.na(gap) & gap %% 7 != 0)) {
      stop("the Dates in `", time_col, "` must be 7 days apart", call. = FALSE)
    }
    return(list(
      w = as.integer(gap / 7),
      back = function(w) {
        return(d0 + 7 * w)
      }
    ))
  }
  if (is.numeric(v)) {
    if (any(!is.na(v) & v != round(v))) {
      stop("the numbers in `", time_col, "` must be whole", call. = FALSE)
    }
    return(list(
      w = as.integer(v),
      back = function(w) {
        return(w)
      }
    ))
  }
  stop(
    "`", time_col, "` must hold ISO weeks, Dates or whole numbers",
    call. = FALSE
  )
}

# The geometric mean of the sampling variances of each week of `s`, on the
# weeks `grid`. NA on a week with no estimate.
.grm_geo_var <- function(s, grid) {
  g <- s[, list(v = exp(mean(log(.grm_s2)))), by = ".grm_w"]
  return(g$v[match(grid, g$.grm_w)])
}

# Bind the per-series results into one data.table with the output names.
# Each backend returns, for its series: `grid` (week indices), `est`, `q`
# (a matrix, one column per prob), `pinc`, `tau`, `i2`, `n`, `weights` (a
# data.table of .grm_row, resid, lambda), `diag` (a one-row list) and `fit`.
.grm_assemble <- function(p, fits, nm, probs, method) {
  out <- data.table::rbindlist(lapply(names(fits), function(k) {
    f <- fits[[k]]
    s <- p$obs[p$obs$.grm_series == k]
    res <- data.table::data.table(.grm_series = k, .grm_w = f$grid)
    if (length(p$id_cols)) {
      ids <- s[1L, p$id_cols, with = FALSE]
      res[, (p$id_cols) := ids]
    }
    res[, (nm$est) := f$est]
    res[, (nm$q) := data.table::as.data.table(f$q)]
    res[, (nm$pinc) := f$pinc]
    res[, (nm$tau) := f$tau]
    res[, (nm$i2) := f$i2]
    res[, (nm$n) := f$n]
    return(res)
  }))
  out[, (p$time_col) := p$back(out$.grm_w)]
  data.table::setcolorder(out, c(p$id_cols, p$time_col))
  out[, c(".grm_series", ".grm_w") := NULL]

  diag <- data.table::rbindlist(lapply(names(fits), function(k) {
    s <- p$obs[p$obs$.grm_series == k]
    dg <- data.table::as.data.table(fits[[k]]$diag)
    if (length(p$id_cols)) {
      dg <- cbind(s[1L, p$id_cols, with = FALSE], dg)
    }
    return(cbind(data.table::data.table(method = method), dg))
  }), fill = TRUE)
  w <- data.table::rbindlist(lapply(fits, `[[`, "weights"))
  data.table::setorderv(w, ".grm_row")
  data.table::setnames(w, ".grm_row", "row")

  data.table::setattr(out, "diagnostics", diag)
  data.table::setattr(out, "indicator_weights", w)
  kept <- Filter(Negate(is.null), lapply(fits, `[[`, "fit"))
  if (length(kept)) {
    data.table::setattr(out, "fits", kept)
  }
  return(out[])
}

#' Build the input of growth_rate_meta_v1() from short-term trends
#'
#' Takes a `csfmt_ensemble_v4` in which [short_term_trend_v4()] has fitted
#' one trend per indicator, and returns the long table that
#' [growth_rate_meta_v1()] takes: one row per series, indicator and week, with
#' the growth rate `r` (the slope of the log mean per week) and its standard
#' error `r_se`.
#'
#' With several draws, `r` is the mean of the draws of the slope, and `r_se`
#' the square root of the mean of the squared standard errors plus the
#' variance of the slope between draws. The trend fits are t-based; the
#' standard error is used as a normal one.
#'
#' The window of [short_term_trend_v4()] ends on the week of the row, so its
#' slope describes the middle of the window, `(width - 1) / 2` weeks earlier.
#' The function does not move it. Indicators fitted with the same `width`
#' share this offset, so it does not change the delays between them that
#' [growth_rate_delays_v1()] estimates; it moves only the weeks of the pooled
#' growth rate. To date the pooled rate at the middle of the window, shift
#' every indicator by `-(width - 1) / 2` with [growth_rate_shift_v1()], or
#' subtract that from the estimated delays.
#' @param x A full `csfmt_ensemble_v4`.
#' @param measures The trend names given to [short_term_trend_v4()], one per
#'   indicator. The names of the vector, if any, become the indicator names.
#' @param group_col The name of the indicator column of the result.
#' @returns A data.table with the identity columns of `x`, its time column,
#'   `group_col`, `r` and `r_se`. Rows without a slope are left out.
#' @examples
#' d <- data.table::data.table(
#'   location_code = "nation",
#'   isoyearweek = sprintf("2023-%02d", 1:20)
#' )
#' set.seed(1)
#' mu <- 20 * exp(0.1 * 1:20)
#' ens <- csfmt_ensemble_v4(
#'   d,
#'   id_cols = "location_code",
#'   draws = list(
#'     cases = matrix(rpois(20 * 50, mu), 20),
#'     admissions = matrix(rpois(20 * 50, mu / 4), 20)
#'   )
#' )
#' ens <- short_term_trend_v4(ens, measure = "cases", width = 5, seed = 1)
#' ens <- short_term_trend_v4(ens, measure = "admissions", width = 5, seed = 1)
#' inp <- growth_rate_meta_input_v4(ens, c("cases", "admissions"))
#' res <- growth_rate_meta_v1(inp, id_cols = "location_code", se = "r_se")
#' @export
growth_rate_meta_input_v4 <- function(x, measures, group_col = "indicator") {
  r <- r_se <- NULL
  .v4_validate_ensemble(x)
  if (!identical(x$state, "full")) {
    stop("`x` must be a full ensemble, not a compressed one", call. = FALSE)
  }
  if (!is.character(measures) || !length(measures) || anyNA(measures)) {
    stop("`measures` must be a character vector of trend names", call. = FALSE)
  }
  labels <- if (is.null(names(measures))) measures else names(measures)
  labels[!nzchar(labels)] <- measures[!nzchar(labels)]
  out <- data.table::rbindlist(lapply(seq_along(measures), function(i) {
    m <- measures[i]
    b_nm <- paste0(m, "_trend_beta1")
    s_nm <- paste0(m, "_trend_se")
    if (!all(c(b_nm, s_nm) %in% names(x$draws))) {
      stop(
        "no trend '", m, "' in `x`: run short_term_trend_v4(name = '", m,
        "') first",
        call. = FALSE
      )
    }
    B <- x$draws[[b_nm]]
    S <- x$draws[[s_nm]]
    ok <- !is.na(B) & !is.na(S)
    B[!ok] <- NA_real_
    S[!ok] <- NA_real_
    n_ok <- rowSums(ok)
    mean_b <- rowMeans(B, na.rm = TRUE)
    var_within <- rowMeans(S^2, na.rm = TRUE)
    var_between <- if (ncol(B) > 1L) {
      matrixStats::rowVars(B, na.rm = TRUE)
    } else {
      rep(0, nrow(B))
    }
    var_between[is.na(var_between)] <- 0
    d <- x$data[, c(x$id_cols, x$time_col), with = FALSE]
    d[, (group_col) := labels[i]]
    d[, r := ifelse(n_ok > 0, mean_b, NA_real_)]
    d[, r_se := ifelse(n_ok > 0, sqrt(var_within + var_between), NA_real_)]
    return(d)
  }))
  return(out[!is.na(r)])
}
