# The stan backend of growth_rate_meta_v1(): the random-walk meta-analysis of
# the nordic trend analysis, inst/stan/growth_rate_meta_rw.stan, fitted with
# cmdstanr. The model compiles once per installed version of the .stan file,
# into the user cache directory of csalert.

.grm_stan_env <- new.env(parent = emptyenv())

.grm_stan_control <- function(control) {
  known <- c(
    "chains", "iter_warmup", "iter_sampling", "parallel_chains",
    "adapt_delta", "max_treedepth", "r_prior_sd", "nu", "refresh", "keep_fit"
  )
  unknown <- setdiff(names(control), known)
  if (length(unknown)) {
    stop(
      "unknown `control` entries for method \"stan\": ",
      paste(unknown, collapse = ", "),
      call. = FALSE
    )
  }
  ctl <- utils::modifyList(
    list(
      chains = 4L,
      iter_warmup = 750L,
      iter_sampling = 750L,
      parallel_chains = NULL,
      adapt_delta = 0.9,
      max_treedepth = 12L,
      r_prior_sd = 0.3,
      nu = 3,
      refresh = 0L,
      keep_fit = FALSE
    ),
    control
  )
  if (is.null(ctl$parallel_chains)) {
    ctl$parallel_chains <- ctl$chains
  }
  return(ctl)
}

# The compiled model. Stops with a message on how to install what is missing.
.grm_stan_model <- function() {
  for (p in c("cmdstanr", "posterior")) {
    if (!requireNamespace(p, quietly = TRUE)) {
      stop(
        "method = \"stan\" needs the package ", p, ". Install it with ",
        "install.packages(\"", p,
        "\", repos = c(\"https://stan-dev.r-universe.dev\", getOption(\"repos\")))",
        call. = FALSE
      )
    }
  }
  path <- tryCatch(cmdstanr::cmdstan_path(), error = function(e) NULL)
  if (is.null(path)) {
    stop(
      "method = \"stan\" needs CmdStan. Install it with ",
      "cmdstanr::install_cmdstan()",
      call. = FALSE
    )
  }
  src <- system.file("stan", "growth_rate_meta_rw.stan", package = "csalert")
  if (!nzchar(src)) {
    stop("the Stan model of csalert is not installed", call. = FALSE)
  }
  key <- paste(digest::digest(file = src, algo = "md5"), path)
  if (identical(.grm_stan_env$key, key)) {
    return(.grm_stan_env$model)
  }
  # One directory per version of the model, so an update recompiles.
  dir <- file.path(
    tools::R_user_dir("csalert", "cache"),
    "stan",
    substr(digest::digest(file = src, algo = "md5"), 1, 12)
  )
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  file <- file.path(dir, "growth_rate_meta_rw.stan")
  if (!file.exists(file)) {
    file.copy(src, file)
  }
  model <- cmdstanr::cmdstan_model(file, quiet = TRUE)
  .grm_stan_env$key <- key
  .grm_stan_env$model <- model
  return(model)
}

.grm_fit_stan <- function(s, probs, control) {
  ctl <- .grm_stan_control(control)
  model <- .grm_stan_model()
  w0 <- min(s$.grm_w)
  grid <- seq.int(w0, max(s$.grm_w))
  tt <- s$.grm_w - w0 + 1L
  data <- list(
    T = length(grid),
    N = nrow(s),
    tt = as.array(tt),
    y = as.array(s$.grm_y),
    se = as.array(sqrt(s$.grm_s2)),
    r_prior_sd = ctl$r_prior_sd,
    nu = ctl$nu
  )
  fit <- model$sample(
    data = data,
    # The caller has set the seed, so this draw is reproducible.
    seed = sample.int(.Machine$integer.max, 1L),
    chains = ctl$chains,
    parallel_chains = ctl$parallel_chains,
    iter_warmup = ctl$iter_warmup,
    iter_sampling = ctl$iter_sampling,
    adapt_delta = ctl$adapt_delta,
    max_treedepth = ctl$max_treedepth,
    refresh = ctl$refresh,
    show_messages = FALSE,
    show_exceptions = FALSE
  )
  R <- posterior::as_draws_matrix(fit$draws("r"))
  SIG <- posterior::as_draws_matrix(fit$draws("sigma_r"))
  LAM <- posterior::as_draws_matrix(fit$draws("lambda"))
  R <- matrix(as.numeric(R), nrow(R))
  SIG <- matrix(as.numeric(SIG), nrow(SIG))
  LAM <- matrix(as.numeric(LAM), nrow(LAM))

  geo <- .grm_geo_var(s, grid)
  I2 <- SIG^2 / (SIG^2 + rep(geo, each = nrow(SIG)))
  r_med <- matrixStats::colMedians(R)

  sm <- fit$summary(
    variables = c("r", "sigma_r", "lambda"),
    "rhat",
    "ess_bulk"
  )
  ds <- fit$diagnostic_summary(quiet = TRUE)
  return(list(
    grid = grid,
    est = r_med,
    q = matrix(
      matrixStats::colQuantiles(R, probs = probs),
      length(grid),
      length(probs)
    ),
    pinc = colMeans(R > 0),
    tau = matrixStats::colMedians(SIG),
    i2 = matrixStats::colMedians(I2),
    n = tabulate(tt, nbins = length(grid)),
    weights = data.table::data.table(
      .grm_row = s$.grm_row,
      resid = s$.grm_y - r_med[tt],
      lambda = colMeans(LAM)
    ),
    diag = list(
      n_obs = nrow(s),
      n_indicators = length(unique(s$.grm_group)),
      divergences = sum(ds$num_divergent),
      max_treedepth_hits = sum(ds$num_max_treedepth),
      max_rhat = max(sm$rhat, na.rm = TRUE),
      min_ess_bulk = min(sm$ess_bulk, na.rm = TRUE),
      tau_mean = mean(matrixStats::colMedians(SIG))
    ),
    fit = if (isTRUE(ctl$keep_fit)) fit
  ))
}
