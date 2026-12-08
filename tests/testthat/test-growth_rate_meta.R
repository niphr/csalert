# growth_rate_meta_v1() and growth_rate_meta_input_v4().

# Four indicators of one true growth rate, with heterogeneity `tau` and
# standard errors between 0.02 and 0.08.
.grm_sim <- function(seed, n_weeks = 80, tau = 0.04, groups = c("a", "b", "c", "d")) {
  set.seed(seed)
  wk <- seq_len(n_weeks)
  r_true <- 0.25 * sin(wk / 9) + 0.05 * cos(wk / 3)
  d <- data.table::rbindlist(lapply(groups, function(g) {
    se <- stats::runif(n_weeks, 0.02, 0.08)
    data.table::data.table(
      indicator = g,
      week = wk,
      r = r_true + stats::rnorm(n_weeks, 0, tau) + stats::rnorm(n_weeks, 0, se),
      r_se = se
    )
  }))
  return(list(d = d, r = r_true))
}

test_that("the spline method recovers the growth rate and tau", {
  x <- .grm_sim(1)
  res <- growth_rate_meta_v1(x$d, time_col = "week", se = "r_se")
  expect_equal(nrow(res), 80L)
  expect_lt(sqrt(mean((res$r_meta - x$r)^2)), 0.025)
  expect_gt(mean(x$r >= res$r_meta_q02x5 & x$r <= res$r_meta_q97x5), 0.85)
  expect_gt(res$r_meta_tau[1], 0.02)
  expect_lt(res$r_meta_tau[1], 0.07)
  expect_true(all(res$r_meta_i2 > 0 & res$r_meta_i2 < 1))
  expect_equal(res$r_meta, res$r_meta_q50x0)
  expect_true(all(res$r_meta_n == 4L))
  expect_true(attr(res, "diagnostics")$converged)
})

test_that("an outlying indicator-week gets a small Student-t weight", {
  x <- .grm_sim(2)
  x$d[indicator == "d" & week %in% 30:32, r := r + 0.6]
  res <- growth_rate_meta_v1(x$d, time_col = "week", se = "r_se")
  w <- attr(res, "indicator_weights")
  out <- which(x$d$indicator == "d" & x$d$week %in% 30:32)
  expect_true(all(w$lambda[out] < 0.2))
  expect_gt(stats::median(w$lambda[-out]), 0.8)
  expect_lt(max(abs(res$r_meta[30:32] - x$r[30:32])), 0.06)

  no_t <- growth_rate_meta_v1(
    x$d, time_col = "week", se = "r_se", control = list(nu = Inf)
  )
  expect_true(all(attr(no_t, "indicator_weights")$lambda == 1))
  expect_gt(no_t$r_meta_tau[1], res$r_meta_tau[1])
})

test_that("a 95 percent interval gives the same fit as its standard error", {
  x <- .grm_sim(3)
  x$d[, `:=`(lo = r - stats::qnorm(0.975) * r_se, hi = r + stats::qnorm(0.975) * r_se)]
  a <- growth_rate_meta_v1(x$d, time_col = "week", se = "r_se")
  b <- growth_rate_meta_v1(x$d, time_col = "week", lower = "lo", upper = "hi")
  expect_equal(a, b, ignore_attr = TRUE, tolerance = 1e-8)
})

test_that("missing weeks are filled and counted", {
  x <- .grm_sim(4)
  d <- x$d[!(indicator == "c" & week %in% 20:30)][!(week %in% 50:52)]
  res <- growth_rate_meta_v1(d, time_col = "week", se = "r_se")
  expect_equal(res$week, 1:80)
  expect_equal(res$r_meta_n[20:30], rep(3L, 11))
  expect_equal(res$r_meta_n[50:52], rep(0L, 3))
  expect_true(all(is.na(res$r_meta_i2[50:52])))
  expect_false(anyNA(res$r_meta))
})

test_that("series are pooled on their own, and one indicator has no tau", {
  x <- .grm_sim(5)
  d <- rbind(
    x$d[, loc := "many"],
    x$d[indicator == "a"][, loc := "one"]
  )
  res <- growth_rate_meta_v1(d, id_cols = "loc", time_col = "week", se = "r_se")
  expect_equal(res[, .N, by = loc]$N, c(80L, 80L))
  expect_true(all(res[loc == "one", r_meta_tau] == 0))
  expect_true(all(is.na(res[loc == "one", r_meta_i2])))
  expect_true(all(res[loc == "many", r_meta_tau] > 0))
  expect_equal(nrow(attr(res, "diagnostics")), 2L)
  expect_equal(attr(res, "diagnostics")$loc, c("many", "one"))
})

test_that("ISO weeks and Dates are written back in their own type", {
  x <- .grm_sim(6, n_weeks = 30)
  mon <- as.Date("2023-12-18") + 7 * (x$d$week - 1)
  x$d[, `:=`(isoyearweek = format(mon, "%G-%V"), date = mon)]
  a <- growth_rate_meta_v1(x$d, se = "r_se")
  expect_type(a$isoyearweek, "character")
  expect_equal(a$isoyearweek[1:3], c("2023-51", "2023-52", "2024-01"))
  b <- growth_rate_meta_v1(x$d, time_col = "date", se = "r_se")
  expect_s3_class(b$date, "Date")
  expect_equal(b$r_meta, a$r_meta)
})

test_that("a smooth tau follows a tau that changes over time", {
  set.seed(7)
  wk <- 1:120
  tau <- ifelse(wk <= 60, 0.01, 0.1)
  d <- data.table::rbindlist(lapply(letters[1:6], function(g) {
    data.table::data.table(
      indicator = g, week = wk,
      r = 0.1 * sin(wk / 10) + stats::rnorm(120, 0, tau) + stats::rnorm(120, 0, 0.02),
      r_se = 0.02
    )
  }))
  res <- growth_rate_meta_v1(
    d, time_col = "week", se = "r_se", control = list(tau = "smooth", nu = Inf)
  )
  expect_lt(mean(res$r_meta_tau[10:50]), 0.04)
  expect_gt(mean(res$r_meta_tau[70:110]), 0.06)
})

test_that("names and probabilities follow the arguments", {
  x <- .grm_sim(8, n_weeks = 30)
  res <- growth_rate_meta_v1(
    x$d, time_col = "week", se = "r_se", name = "pooled", probs = c(0.1, 0.9)
  )
  expect_named(
    res,
    c("week", "pooled", "pooled_q10x0", "pooled_q90x0", "pooled_pinc",
      "pooled_tau", "pooled_i2", "pooled_n")
  )
  expect_true(all(res$pooled_q10x0 < res$pooled & res$pooled < res$pooled_q90x0))
})

test_that("the input is checked", {
  x <- .grm_sim(9, n_weeks = 20)
  expect_error(growth_rate_meta_v1(x$d, time_col = "week"), "either `se`")
  expect_error(
    growth_rate_meta_v1(x$d, time_col = "week", se = "r_se", lower = "r"),
    "either `se`"
  )
  expect_error(
    growth_rate_meta_v1(rbind(x$d, x$d[1]), time_col = "week", se = "r_se"),
    "more than one estimate"
  )
  expect_error(
    growth_rate_meta_v1(x$d[, week := week + 0.5], time_col = "week", se = "r_se"),
    "whole"
  )
  x <- .grm_sim(9, n_weeks = 20)
  expect_error(growth_rate_meta_v1(x$d, se = "r_se"), "`time_col`")
  expect_error(
    growth_rate_meta_v1(x$d, time_col = "week", se = "r_se", control = list(bad = 1)),
    "unknown `control`"
  )
  expect_error(
    growth_rate_meta_v1(x$d, time_col = "week", se = "r_se", method = "stan"),
    "needs a `seed`"
  )
})

test_that("the random-number state of the caller is kept", {
  x <- .grm_sim(10, n_weeks = 20)
  set.seed(42)
  before <- .Random.seed
  growth_rate_meta_v1(x$d, time_col = "week", se = "r_se", seed = 3)
  expect_identical(.Random.seed, before)
})

test_that("growth_rate_meta_input_v4() reads the trends of short_term_trend_v4()", {
  d <- data.table::data.table(
    location_code = "nation",
    isoyearweek = sprintf("2023-%02d", 1:30)
  )
  set.seed(11)
  mu <- 50 * exp(0.3 * sin(1:30 / 5))
  ens <- csfmt_ensemble_v4(
    d,
    id_cols = "location_code",
    draws = list(
      cases = matrix(stats::rpois(30, mu), 30),
      admissions = matrix(stats::rpois(30 * 20, mu / 2), 30)
    )
  )
  ens <- short_term_trend_v4(ens, "cases", width = 5, seed = 1)
  ens <- short_term_trend_v4(ens, "admissions", width = 5, seed = 1)
  inp <- growth_rate_meta_input_v4(ens, c(cases = "cases", adm = "admissions"))

  # One draw: the slope and its standard error as they are.
  one <- inp[indicator == "cases"]
  b1 <- ens$draws$cases_trend_beta1[, 1]
  expect_equal(one$r, b1[!is.na(b1)])
  expect_equal(one$r_se, ens$draws$cases_trend_se[!is.na(b1), 1])
  # Several draws: the mean slope, and the total variance.
  B <- ens$draws$admissions_trend_beta1
  S <- ens$draws$admissions_trend_se
  i <- 10
  adm <- inp[indicator == "adm" & isoyearweek == ens$data$isoyearweek[i]]
  expect_equal(adm$r, mean(B[i, ]))
  expect_equal(adm$r_se, sqrt(mean(S[i, ]^2) + stats::var(B[i, ])))
  expect_equal(sort(unique(inp$indicator)), c("adm", "cases"))

  res <- growth_rate_meta_v1(inp, id_cols = "location_code", se = "r_se")
  expect_equal(res$isoyearweek, sprintf("2023-%02d", 5:30))
  expect_error(growth_rate_meta_input_v4(ens, "deaths"), "no trend 'deaths'")
})

test_that("the stan method fits and agrees with the spline method", {
  skip_on_cran()
  skip_if_not_installed("cmdstanr")
  skip_if_not_installed("posterior")
  skip_if(is.null(tryCatch(cmdstanr::cmdstan_path(), error = function(e) NULL)))
  x <- .grm_sim(12, n_weeks = 40)
  x$d <- x$d[!(indicator == "b" & week %in% 10:15)]
  res <- growth_rate_meta_v1(
    x$d, time_col = "week", se = "r_se", method = "stan", seed = 1,
    control = list(chains = 2, iter_warmup = 400, iter_sampling = 400)
  )
  sp <- growth_rate_meta_v1(x$d, time_col = "week", se = "r_se")
  expect_equal(names(res), names(sp))
  expect_equal(res$r_meta_n, sp$r_meta_n)
  expect_gt(stats::cor(res$r_meta, sp$r_meta), 0.95)
  expect_gt(mean(x$r >= res$r_meta_q02x5 & x$r <= res$r_meta_q97x5), 0.85)
  dg <- attr(res, "diagnostics")
  expect_lt(dg$max_rhat, 1.05)
  expect_true(all(res$r_meta_pinc >= 0 & res$r_meta_pinc <= 1))

  again <- growth_rate_meta_v1(
    x$d, time_col = "week", se = "r_se", method = "stan", seed = 1,
    control = list(chains = 2, iter_warmup = 400, iter_sampling = 400)
  )
  expect_equal(again$r_meta, res$r_meta)
})

test_that("an imprecise indicator does not pin tau at 0", {
  # Two precise indicators that disagree, and one with standard errors so large
  # that the plain mean of e^2 - s^2 is negative. EM started from that would
  # stay at tau = 0.
  set.seed(3)
  wk <- 1:100
  r0 <- 0.2 * sin(wk / 8)
  mk <- function(g, se) {
    data.table::data.table(
      indicator = g, week = wk, r = r0 + rnorm(100, 0, 0.04) + rnorm(100, 0, se), r_se = se
    )
  }
  d <- rbind(mk("hosp", 0.02), mk("lab", 0.02), mk("deaths", 0.4))
  for (tau in c("constant", "smooth")) {
    res <- growth_rate_meta_v1(d, time_col = "week", se = "r_se", control = list(tau = tau))
    expect_gt(mean(res$r_meta_tau), 0.02)
    expect_gt(mean(res$r_meta_q02x5 <= r0 & r0 <= res$r_meta_q97x5), 0.9)
  }
})
