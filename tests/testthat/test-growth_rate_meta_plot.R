# growth_rate_meta_plot_v1().

.grp_fit <- function() {
  set.seed(1)
  wk <- 1:50
  d <- data.table::data.table(
    indicator = rep(c("a", "b", "c"), each = 50),
    week = rep(wk, 3),
    r = rep(0.2 * sin(wk / 6), 3) + stats::rnorm(150, 0, 0.03),
    r_se = 0.03
  )
  d[indicator == "c" & week == 20, r := r + 0.5]
  d <- d[week <= 47 | indicator == "a"]
  res <- growth_rate_meta_v1(d, time_col = "week", se = "r_se")
  return(list(d = d, res = res))
}

test_that("the trend plot has three panels", {
  skip_if_not_installed("ggplot2")
  f <- .grp_fit()
  p <- growth_rate_meta_plot_v1(f$res, f$d, time_col = "week", se = "r_se")
  expect_s3_class(p, "ggplot")
  b <- ggplot2::ggplot_build(p)
  expect_setequal(
    as.character(b$layout$layout$panel),
    c("Indicators", "Pooled", "I2")
  )
  # Without se, no ribbons for the indicators.
  p0 <- growth_rate_meta_plot_v1(f$res, f$d, time_col = "week")
  expect_equal(length(p0$layers), length(p$layers) - 1L)
})

test_that("the lambda plot shows the outlier", {
  skip_if_not_installed("ggplot2")
  f <- .grp_fit()
  p <- growth_rate_meta_plot_v1(f$res, f$d, type = "lambda", time_col = "week")
  expect_s3_class(p, "ggplot")
  expect_equal(nrow(p$data), nrow(f$d))
  low <- p$data[lambda < 0.5]
  expect_equal(as.character(low$group), "c")
  expect_equal(low$time, 20L)
})

test_that("weeks zooms on the right edge", {
  skip_if_not_installed("ggplot2")
  f <- .grp_fit()
  p <- growth_rate_meta_plot_v1(f$res, f$d, time_col = "week", weeks = 8)
  b <- ggplot2::ggplot_build(p)
  expect_equal(range(unlist(lapply(b$data[-1], `[[`, "x"))), c(43, 50))
  l <- growth_rate_meta_plot_v1(f$res, f$d, type = "lambda", time_col = "week", weeks = 8)
  expect_equal(range(l$data$time), c(43L, 50L))
})

test_that("the input is checked", {
  skip_if_not_installed("ggplot2")
  f <- .grp_fit()
  two <- rbind(f$d[, loc := "x"], data.table::copy(f$d)[, loc := "y"])
  res2 <- growth_rate_meta_v1(two, id_cols = "loc", time_col = "week", se = "r_se")
  expect_error(growth_rate_meta_plot_v1(res2, two, time_col = "week"), "more than one series")
  expect_error(growth_rate_meta_plot_v1(f$d, f$d, time_col = "week"), "output of growth_rate_meta_v1")
  expect_error(growth_rate_meta_plot_v1(f$res, f$d[1:5], time_col = "week"), "not the table")
  expect_error(growth_rate_meta_plot_v1(f$res, f$d, time_col = "week", name = "x"), "no columns")
  expect_error(growth_rate_meta_plot_v1(f$res, f$d, time_col = "week", se = "x"), "not a column")
})
