#' Plot a pooled growth rate with its indicators
#'
#' Two views of one series of [growth_rate_meta_v1()], after the figures of
#' the nordic trend analysis.
#'
#' `type = "trend"` draws three panels that share the time axis:
#' - **Indicators**: the (shifted) growth rate of each indicator, with its
#'   interval when `se` is given.
#' - **Pooled**: the pooled growth rate with its interval.
#' - **I2**: the share of the variation between the indicators that is
#'   heterogeneity rather than sampling error. With the default constant tau
#'   it is nearly flat; fit with `control = list(tau = "smooth")` to see it
#'   change over time.
#'
#' `type = "lambda"` draws the Student-t weight \eqn{\lambda} of each
#' indicator-week as a heatmap: blue where the indicator is taken into the
#' pooled growth rate, red where it is set aside as an outlier. The colour
#' scale is centred on \eqn{\lambda} = 0.5 and fixed, so plots of different
#' series compare. Weeks without an estimate are blank.
#'
#' Both views end on the last week of the pooled growth rate. With
#' `growth_rate_shift_v1(anchor = "last")`, that is the week the last
#' indicator's estimate actually belongs to.
#' @param res The output of [growth_rate_meta_v1()], for one series.
#' @param x The table that was passed to [growth_rate_meta_v1()] to make
#'   `res`, usually the output of [growth_rate_shift_v1()]. The weights of
#'   `res` refer to its rows.
#' @param type `"trend"` or `"lambda"`, see Details.
#' @param group_col,time_col,estimate,se As given to [growth_rate_meta_v1()].
#'   `se` is only used for the intervals of the indicators.
#' @param name As given to [growth_rate_meta_v1()].
#' @param weeks `NULL` for the whole series, or the number of last weeks to
#'   show, to look at the right edge.
#' @returns A ggplot object.
#' @examples
#' wk <- 1:60
#' f <- function(t) 0.3 * sin(t / 8)
#' d <- data.table::data.table(
#'   indicator = rep(c("cases", "admissions", "wastewater"), each = 60),
#'   week = rep(wk, 3),
#'   r = c(f(wk), f(wk - 1.5), f(wk + 1)) + rnorm(180, 0, 0.02),
#'   r_se = 0.02
#' )
#' d <- d[week <= 58 | indicator == "wastewater"]
#' dl <- growth_rate_delays_v1(d, time_col = "week", ref = "cases")
#' sh <- growth_rate_shift_v1(d, dl, time_col = "week", anchor = "last")
#' res <- growth_rate_meta_v1(sh, time_col = "week", se = "r_se")
#' if (requireNamespace("ggplot2", quietly = TRUE)) {
#'   growth_rate_meta_plot_v1(res, sh, time_col = "week", se = "r_se")
#'   growth_rate_meta_plot_v1(res, sh, type = "lambda", time_col = "week")
#' }
#' @export
growth_rate_meta_plot_v1 <- function(
  res,
  x,
  type = c("trend", "lambda"),
  group_col = "indicator",
  time_col = "isoyearweek",
  estimate = "r",
  se = NULL,
  name = "r_meta",
  weeks = NULL
) {
  time <- value <- panel <- group <- lo <- hi <- lambda <- NULL
  type <- match.arg(type)
  if (!requireNamespace("ggplot2", quietly = TRUE)) {
    stop("growth_rate_meta_plot_v1() needs the package ggplot2", call. = FALSE)
  }
  diag <- attr(res, "diagnostics")
  w <- attr(res, "indicator_weights")
  if (is.null(diag) || is.null(w)) {
    stop("`res` must be the output of growth_rate_meta_v1()", call. = FALSE)
  }
  if (nrow(diag) != 1L) {
    stop("`res` holds more than one series: plot one at a time", call. = FALSE)
  }
  x <- data.table::as.data.table(x)
  for (v in c(group_col, time_col, estimate, se)) {
    if (!v %in% names(x)) {
      stop("`", v, "` is not a column of `x`", call. = FALSE)
    }
  }
  if (max(w$row) > nrow(x)) {
    stop("`x` is not the table that `res` was fitted to", call. = FALSE)
  }
  qs <- grep(paste0("^", name, "_q[0-9]{2}x[0-9]$"), names(res), value = TRUE)
  i2 <- paste0(name, "_i2")
  if (!all(c(name, i2) %in% names(res)) || length(qs) < 2L) {
    stop("`res` has no columns named after `name` = '", name, "'", call. = FALSE)
  }
  qv <- .v4_q_value(sub(paste0(name, "_"), "", qs))
  q_lo <- qs[which.min(qv)]
  q_hi <- qs[which.max(qv)]

  as_time <- function(v) {
    if (is.character(v) || is.factor(v)) {
      return(.v4_isoyearweek_week_start(as.character(v)))
    }
    return(v)
  }
  pooled_time <- as_time(res[[time_col]])
  first <- min(pooled_time)
  if (!is.null(weeks)) {
    if (!.v4_is_whole_number(weeks) || weeks < 1) {
      stop("`weeks` must be NULL or one whole number of at least 1", call. = FALSE)
    }
    first <- sort(unique(pooled_time), decreasing = TRUE)[min(weeks, length(pooled_time))]
  }
  keep <- function(d) d[d$time >= first & d$time <= max(pooled_time)]

  ind <- keep(data.table::data.table(
    time = as_time(x[[time_col]]),
    group = as.character(x[[group_col]]),
    value = as.numeric(x[[estimate]]),
    lo = if (is.null(se)) NA_real_ else x[[estimate]] - 1.96 * x[[se]],
    hi = if (is.null(se)) NA_real_ else x[[estimate]] + 1.96 * x[[se]],
    lambda = NA_real_
  ))

  if (type == "lambda") {
    lam <- data.table::data.table(
      time = as_time(x[[time_col]][w$row]),
      group = as.character(x[[group_col]][w$row]),
      lambda = w$lambda
    )
    lam <- keep(lam)
    lam[, group := factor(group, levels = rev(unique(ind$group)))]
    p <- ggplot2::ggplot(lam, ggplot2::aes(x = time, y = group, fill = log2(lambda))) +
      ggplot2::geom_tile() +
      ggplot2::scale_fill_gradient2(
        low = "#b2182b", mid = "#f7f7f7", high = "#2166ac",
        midpoint = log2(0.5), limits = log2(c(0.125, 1.25)),
        oob = scales::squish, name = expression(lambda),
        breaks = log2(c(0.125, 0.25, 0.5, 1)),
        labels = c("0.13", "0.25", "0.50", "1.00")
      ) +
      ggplot2::labs(x = NULL, y = NULL) +
      ggplot2::theme_minimal() +
      ggplot2::theme(panel.grid = ggplot2::element_blank())
    return(p)
  }

  panels <- c("Indicators", "Pooled", "I2")
  pan <- function(p) factor(p, levels = panels)
  ind[, panel := pan("Indicators")]
  pooled <- keep(data.table::data.table(
    time = pooled_time,
    value = res[[name]],
    lo = res[[q_lo]],
    hi = res[[q_hi]],
    panel = pan("Pooled")
  ))
  het <- keep(data.table::data.table(
    time = pooled_time,
    value = res[[i2]],
    panel = pan("I2")
  ))
  # I2 spans 0 to 1, whatever the data.
  limits <- data.table::data.table(time = max(pooled_time), value = c(0, 1), panel = pan("I2"))
  zero <- data.table::data.table(value = 0, panel = pan(c("Indicators", "Pooled")))

  p <- ggplot2::ggplot(mapping = ggplot2::aes(x = time, y = value)) +
    ggplot2::geom_hline(
      data = zero,
      ggplot2::aes(yintercept = value),
      linetype = "dashed",
      colour = "grey60"
    )
  if (!is.null(se)) {
    p <- p + ggplot2::geom_ribbon(
      data = ind,
      ggplot2::aes(ymin = lo, ymax = hi, fill = group, group = group),
      alpha = 0.2
    )
  }
  p <- p +
    ggplot2::geom_line(data = ind, ggplot2::aes(colour = group, group = group)) +
    ggplot2::geom_ribbon(data = pooled, ggplot2::aes(ymin = lo, ymax = hi), alpha = 0.2) +
    ggplot2::geom_line(data = pooled) +
    ggplot2::geom_line(data = het) +
    ggplot2::geom_blank(data = limits) +
    ggplot2::facet_grid(panel ~ ., scales = "free_y", switch = "y") +
    ggplot2::labs(x = NULL, y = NULL, colour = NULL, fill = NULL) +
    ggplot2::theme_minimal() +
    ggplot2::theme(
      strip.placement = "outside",
      legend.position = "bottom"
    )
  return(p)
}
