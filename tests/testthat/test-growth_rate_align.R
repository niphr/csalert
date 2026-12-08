# growth_rate_delays_v1() and growth_rate_shift_v1().

# A smooth growth rate, read by indicators that lead it by `leads` weeks.
.gra_sim <- function(leads = c(admissions = 0, cases = 1.5, deaths = -2.25),
                     n_weeks = 120, noise = 0, seed = 1) {
  set.seed(seed)
  f <- function(t) 0.3 * sin(t / 7) + 0.1 * cos(t / 3)
  wk <- seq_len(n_weeks)
  return(data.table::rbindlist(lapply(names(leads), function(g) {
    data.table::data.table(
      indicator = g,
      week = wk,
      r = f(wk + leads[[g]]) + stats::rnorm(n_weeks, 0, noise),
      r_se = 0.03
    )
  })))
}

test_that("known fractional delays are recovered", {
  x <- .gra_sim()
  dl <- growth_rate_delays_v1(x, time_col = "week", ref = "admissions")
  expect_equal(dl$indicator, c("cases", "deaths"))
  expect_equal(dl$ref, c("admissions", "admissions"))
  expect_equal(dl$delay, c(1.5, -2.25), tolerance = 0.02)
  expect_true(all(dl$peak_cor > 0.99))
  expect_true(all(dl$near_lo <= dl$delay & dl$delay <= dl$near_hi))

  noisy <- growth_rate_delays_v1(
    .gra_sim(noise = 0.03, seed = 2), time_col = "week", ref = "admissions"
  )
  expect_equal(noisy$delay, c(1.5, -2.25), tolerance = 0.3)
})

test_that("shifting by the delays lines the series up", {
  x <- .gra_sim()
  dl <- growth_rate_delays_v1(x, time_col = "week", ref = "admissions")
  sh <- growth_rate_shift_v1(x, dl, time_col = "week")
  expect_named(sh, c("indicator", "week", "r", "r_se", "delay"))
  w <- data.table::dcast(sh, week ~ indicator, value.var = "r")
  w <- w[stats::complete.cases(w)]
  expect_lt(max(abs(w$cases - w$admissions)), 0.03)
  expect_lt(max(abs(w$deaths - w$admissions)), 0.03)
  # The reference is not moved, and nothing starts before it.
  expect_equal(sh[indicator == "admissions", r], x[indicator == "admissions", r])
  expect_equal(min(sh$week), 1L)
  expect_equal(unique(sh[indicator == "cases", delay]), dl$delay[1])
})

test_that("a shift is a linear interpolation between neighbouring weeks", {
  x <- data.table::data.table(
    indicator = "a", week = 1:4, r = c(0, 1, 4, 9), r_se = c(1, 2, 3, 4)
  )
  sh <- growth_rate_shift_v1(
    x, data.table::data.table(indicator = "a", delay = 0.25), time_col = "week"
  )
  # The value in week t is the series at t - 0.25.
  expect_equal(sh$week, 2:4)
  expect_equal(sh$r, c(0.75, 3.25, 7.75))
  expect_equal(sh$r_se, c(1.75, 2.75, 3.75))
})

test_that("gaps are not bridged", {
  x <- data.table::data.table(
    indicator = "a", week = c(1:5, 9:12), r = as.numeric(1:9), r_se = 0.1
  )
  sh <- growth_rate_shift_v1(
    x, data.table::data.table(indicator = "a", delay = 0.5), time_col = "week"
  )
  expect_false(any(sh$week %in% 6:9))
  expect_equal(sh$week, c(2:5, 10:12))

  # Across a gap the cross-correlation uses only weeks with a value at every lag.
  y <- .gra_sim()
  dl_full <- growth_rate_delays_v1(y, time_col = "week", ref = "admissions")
  y <- y[!(indicator == "cases" & week %in% 50:60)]
  dl_gap <- growth_rate_delays_v1(y, time_col = "week", ref = "admissions")
  expect_lt(dl_gap$n_weeks[1], dl_full$n_weeks[1] - 10)
  expect_equal(dl_gap$delay, dl_full$delay, tolerance = 0.05)
})

test_that("a window limits the reference weeks only", {
  x <- .gra_sim()
  dl <- growth_rate_delays_v1(
    x, time_col = "week", ref = "admissions", window = c(41, 80)
  )
  expect_equal(dl$n_weeks, c(40L, 40L))
  expect_equal(dl$delay, c(1.5, -2.25), tolerance = 0.02)
})

test_that("series are aligned on their own, and ISO weeks round-trip", {
  a <- .gra_sim()[, loc := "a"]
  b <- .gra_sim(c(admissions = 0, cases = -1, deaths = 3))[, loc := "b"]
  x <- rbind(a, b)
  mon <- as.Date("2022-01-03") + 7 * (x$week - 1)
  x[, isoyearweek := format(mon, "%G-%V")]
  dl <- growth_rate_delays_v1(x, id_cols = "loc", ref = "admissions")
  expect_equal(dl$loc, c("a", "a", "b", "b"))
  expect_equal(dl$delay, c(1.5, -2.25, -1, 3), tolerance = 0.02)
  sh <- growth_rate_shift_v1(x, dl, id_cols = "loc")
  expect_type(sh$isoyearweek, "character")
  expect_equal(min(sh[loc == "a", isoyearweek]), "2022-01")
  res <- growth_rate_meta_v1(sh, id_cols = "loc", se = "r_se")
  expect_true(all(res$r_meta_tau < 0.02))
})

test_that("a delay table written by hand works, and indicators not in it stay", {
  x <- .gra_sim()
  sh <- growth_rate_shift_v1(
    x, data.table::data.table(indicator = "cases", delay = 1.5), time_col = "week"
  )
  expect_equal(sh[indicator == "deaths", r], x[indicator == "deaths", r])
  expect_equal(unique(sh[indicator == "deaths", delay]), 0)
  # No `ref` column: no cut at the start of a reference.
  expect_equal(min(sh[indicator == "cases", week]), 3L)
})

test_that("the input is checked", {
  x <- .gra_sim()
  expect_error(growth_rate_delays_v1(x, time_col = "week", ref = "nope"), "`ref`")
  expect_error(
    growth_rate_delays_v1(x[indicator == "admissions"], time_col = "week", ref = "admissions"),
    "no indicator other than"
  )
  expect_error(
    growth_rate_shift_v1(x, data.table::data.table(indicator = "cases"), time_col = "week"),
    "must have the columns"
  )
  expect_error(
    growth_rate_shift_v1(
      x,
      data.table::data.table(indicator = c("cases", "cases"), delay = 1:2),
      time_col = "week"
    ),
    "more than one delay"
  )
  expect_error(
    growth_rate_shift_v1(x, data.table::data.table(indicator = "cases", delay = 1),
      time_col = "week", cols = "nope"),
    "`cols`"
  )
})

test_that("anchor = 'last' keeps the weeks of the indicator that ends last", {
  # Real time: every indicator has estimates up to week 99 of its own time.
  x <- .gra_sim(c(admissions = 0, cases = 1.5, deaths = -2.25))[week <= 99]
  dl <- growth_rate_delays_v1(x, time_col = "week", ref = "admissions")
  ref <- growth_rate_shift_v1(x, dl, time_col = "week")
  last <- growth_rate_shift_v1(x, dl, time_col = "week", anchor = "last")
  # On the reference's time, the leading cases run past the data.
  expect_gt(max(ref$week), 99L)
  # Anchored on cases, which end last, the series end at week 99.
  expect_equal(attr(last, "anchor"), c(all = "cases"))
  expect_equal(max(last$week), 99L)
  expect_equal(last[indicator == "cases", r], x[indicator == "cases" & week >= min(last$week), r])
  expect_equal(unique(last[indicator == "cases", delay]), 0)
  # The delays between the indicators stay the same.
  d_ref <- ref[, .(d = delay[1]), by = indicator]
  d_last <- last[, .(d = delay[1]), by = indicator]
  expect_equal(d_ref$d - d_last$d, rep(dl$delay[dl$indicator == "cases"], 3))
  expect_null(attr(ref, "anchor"))
})
