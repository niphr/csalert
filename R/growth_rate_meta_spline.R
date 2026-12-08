# The spline backend of growth_rate_meta_v1(): a penalised regression spline
# of the pooled growth rate, with the known sampling variances plus a
# between-indicator variance tau^2 / lambda as fixed weights. tau^2 and the
# Student-t weights lambda of the indicator effects come from an EM algorithm
# for the normal / Student-t random-effects model, as in the stan method. See the Details of growth_rate_meta_v1().

.grm_spline_control <- function(control, n_weeks) {
  ctl <- utils::modifyList(
    list(
      k = max(4L, as.integer(ceiling(n_weeks / 3))),
      tau = "constant",
      k_tau = NULL,
      nu = 3,
      maxit = 50L,
      tol = 1e-6
    ),
    control
  )
  unknown <- setdiff(
    names(control),
    c("k", "tau", "k_tau", "nu", "maxit", "tol")
  )
  if (length(unknown)) {
    stop(
      "unknown `control` entries for method \"spline\": ",
      paste(unknown, collapse = ", "),
      call. = FALSE
    )
  }
  ctl$tau <- match.arg(ctl$tau, c("constant", "smooth"))
  if (!is.numeric(ctl$nu) || length(ctl$nu) != 1L || !(ctl$nu > 0)) {
    stop("`control$nu` must be one positive number, or Inf", call. = FALSE)
  }
  if (is.null(ctl$k_tau)) {
    ctl$k_tau <- max(3L, as.integer(round(ctl$k / 3)))
  }
  return(ctl)
}

# The REML fit of the pooled spline with the weights `wt`, by mgcv.
.grm_spline_gam <- function(t, y, wt, k) {
  if (k < 3L) {
    return(mgcv::gam(y ~ 1, weights = wt, scale = 1, method = "REML"))
  }
  return(mgcv::gam(
    y ~ s(t, bs = "cr", k = k),
    weights = wt,
    scale = 1,
    method = "REML"
  ))
}

# The cubic regression spline basis of `t`, with the constant kept in, and its
# penalty. With k < 3, a constant with no penalty.
.grm_basis <- function(t, k) {
  if (k < 3L) {
    return(list(sm = NULL, X = matrix(1, length(t), 1L), S = matrix(0, 1L, 1L)))
  }
  sm <- mgcv::smoothCon(
    mgcv::s(t, bs = "cr", k = k),
    data = data.frame(t = t),
    absorb.cons = FALSE
  )[[1]]
  return(list(sm = sm, X = sm$X, S = sm$S[[1]]))
}

# The penalised weighted least-squares fit at a fixed smoothing parameter
# `sp`: the fitted values, the leverages and the coefficients. At the `sp`
# that mgcv::gam() chose, it gives the fit of mgcv::gam().
.grm_pls <- function(B, y, wt, sp) {
  A <- crossprod(B$X, wt * B$X) + sp * B$S
  Ai <- solve(A)
  b <- Ai %*% crossprod(B$X, wt * y)
  return(list(
    mu = drop(B$X %*% b),
    hat = rowSums((B$X %*% Ai) * B$X) * wt,
    b = drop(b)
  ))
}

# The EM iterations whose spline fits choose the smoothing parameters by
# REML. Later iterations hold them fixed and solve the penalised least
# squares directly, which is many times faster. The final fit chooses them
# again by REML.
.GRM_SPLINE_REML_ITER <- 3L

# The Gamma log-link smooth of `z` on the basis `B`, by penalised IRLS at the
# smoothing parameter `sp`, starting from the coefficients `b`.
.grm_gamma_smooth <- function(B, z, sp, b) {
  for (i in 1:25) {
    eta <- drop(B$X %*% b)
    mu <- exp(eta)
    work <- eta + (z - mu) / mu
    b_new <- .grm_pls(B, work, rep(1, length(z)), sp)$b
    done <- max(abs(b_new - b)) < 1e-8
    b <- b_new
    if (done) break
  }
  return(b)
}

.grm_fit_spline <- function(s, probs, control) {
  w0 <- min(s$.grm_w)
  grid <- seq.int(w0, max(s$.grm_w))
  ctl <- .grm_spline_control(control, length(grid))
  t <- s$.grm_w - w0
  y <- s$.grm_y
  s2 <- s$.grm_s2
  n_obs <- length(y)
  n_t <- length(unique(t))
  k <- min(ctl$k, n_t)
  k_tau <- min(ctl$k_tau, n_t)
  smooth_tau <- ctl$tau == "smooth" && k_tau >= 3L
  # tau is identified only where at least two indicators share a week.
  multi <- any(tabulate(t + 1L) >= 2L)

  B <- .grm_basis(t, k)
  B_tau <- if (smooth_tau) .grm_basis(t, k_tau)
  tau2 <- rep(0, n_obs)
  lambda <- rep(1, n_obs)
  mu_old <- rep(Inf, n_obs)
  b_tau <- NULL
  sp_tau <- NULL
  converged <- FALSE
  it <- 0L
  while (it < ctl$maxit) {
    it <- it + 1L
    wt <- 1 / (s2 + tau2 / lambda)
    if (it <= .GRM_SPLINE_REML_ITER) {
      g <- .grm_spline_gam(t, y, wt, k)
      sp <- if (k >= 3L) g$sp else 0
    }
    fit <- .grm_pls(B, y, wt, sp)
    mu <- fit$mu
    tau2_old <- tau2
    if (multi) {
      # E-step: the conditional mean and variance of the indicator effect u
      # given the residual, which is corrected for the leverage of the spline.
      # With tau^2 at 0 this starts tau^2 at a moment estimate instead. Each
      # term is cut at 0 before the mean: an indicator with large standard
      # errors would otherwise pull the mean below 0, and EM started at
      # tau^2 = 0 stays there.
      e <- (y - mu) / sqrt(1 - pmin(fit$hat, 0.99))
      if (all(tau2 == 0)) {
        tau2 <- rep(max(mean(pmax(e^2 - s2, 0)), 1e-8), n_obs)
      }
      P <- 1 / (lambda / tau2 + 1 / s2)
      m <- P * e / s2
      Eu2 <- m^2 + P
      if (is.finite(ctl$nu)) {
        lambda <- (ctl$nu + 1) / (ctl$nu + Eu2 / tau2)
      }
      # M-step for tau^2: constant, or a smooth function of time.
      z <- lambda * Eu2
      if (!smooth_tau) {
        tau2 <- rep(max(mean(z), 1e-8), n_obs)
      } else {
        if (it <= .GRM_SPLINE_REML_ITER) {
          g_tau <- mgcv::gam(
            z ~ s(t, bs = "cr", k = k_tau),
            family = stats::Gamma(link = "log"),
            method = "REML"
          )
          sp_tau <- g_tau$sp
          # The same function on the basis with the constant kept in.
          b_tau <- .grm_pls(B_tau, as.numeric(stats::predict(g_tau)), rep(1, n_obs), 1e-8)$b
        }
        b_tau <- .grm_gamma_smooth(B_tau, z, sp_tau, b_tau)
        tau2 <- pmax(exp(drop(B_tau$X %*% b_tau)), 1e-8)
      }
    }
    if (
      max(abs(mu - mu_old)) < ctl$tol &&
        max(abs(tau2 - tau2_old)) < ctl$tol
    ) {
      converged <- TRUE
      break
    }
    mu_old <- mu
  }
  # The final fit with the final weights.
  fit <- .grm_spline_gam(t, y, 1 / (s2 + tau2 / lambda), k)
  e <- y - as.numeric(stats::fitted(fit))

  pr <- stats::predict(fit, newdata = data.frame(t = grid - w0), se.fit = TRUE)
  mu_g <- as.numeric(pr$fit)
  se_g <- as.numeric(pr$se.fit)
  q <- mu_g + outer(se_g, stats::qnorm(probs))

  if (!multi) {
    tau2_g <- rep(0, length(grid))
  } else if (smooth_tau) {
    Xg <- mgcv::PredictMat(B_tau$sm, data.frame(t = grid - w0))
    tau2_g <- pmax(exp(drop(Xg %*% b_tau)), 1e-8)
  } else {
    tau2_g <- rep(tau2[1], length(grid))
  }
  geo <- .grm_geo_var(s, grid)
  i2 <- if (multi) tau2_g / (tau2_g + geo) else rep(NA_real_, length(grid))

  return(list(
    grid = grid,
    est = mu_g,
    q = q,
    pinc = stats::pnorm(mu_g / se_g),
    tau = sqrt(tau2_g),
    i2 = i2,
    n = tabulate(t + 1L, nbins = length(grid)),
    weights = data.table::data.table(
      .grm_row = s$.grm_row,
      resid = e,
      lambda = lambda
    ),
    diag = list(
      n_obs = n_obs,
      n_indicators = length(unique(s$.grm_group)),
      iterations = it,
      converged = converged,
      k = k,
      edf = sum(fit$edf),
      tau_mean = mean(sqrt(tau2_g))
    ),
    fit = NULL
  ))
}
