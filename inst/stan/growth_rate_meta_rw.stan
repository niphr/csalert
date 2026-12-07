// Random-walk meta-analysis of growth rates, the model behind
// growth_rate_meta_v1(method = "stan").
//
// Ported from meta_analysis_rw_new.stan of the nordic trend analysis, with two
// changes that leave the posterior of the remaining parameters unchanged,
// - The data are long: one entry per observed indicator-week, so a missing
//   indicator-week leaves the likelihood instead of entering with sd 1e6.
// - The indicator effect ri = r + sigma_r * ri_z / sqrt(lambda) is integrated
//   out analytically: y ~ normal(r, sqrt(se^2 + sigma_r^2 / lambda)). That
//   removes one parameter per observation.
// and one addition: beta_rw ~ normal(0, 1), where the original had a flat
// prior, so that the posterior is proper also for a short series.

data {
  int<lower=1> T;                       // weeks, first to last
  int<lower=1> N;                       // observed indicator-weeks
  array[N] int<lower=1, upper=T> tt;    // week of each observation
  vector[N] y;                          // growth-rate estimate
  vector<lower=0>[N] se;                // its standard error
  real<lower=0> r_prior_sd;             // prior sd of r in week 1
  real<lower=0> nu;                     // Student-t degrees of freedom
}

parameters {
  vector[T] r;                          // pooled growth rate
  vector[T] sigma_r_z;                  // standardised log sigma_r
  real log_sigma_r_mean;                // mean of log(sigma_r)
  real<lower=0> sigma_r_sd;             // sd of log(sigma_r)
  real beta_rw;                         // AR(1) coefficient of r
  real<lower=0> sigma_rw;               // innovation sd of r
  vector<lower=0>[N] lambda;            // Student-t scale mixture weights
}

transformed parameters {
  // Non-centred on the log scale: the centred form is Neal's funnel.
  vector<lower=0>[T] sigma_r = exp(log_sigma_r_mean + sigma_r_sd * sigma_r_z);
}

model {
  log_sigma_r_mean ~ normal(-2.5, 1.5);
  sigma_r_sd ~ normal(0, 0.5);
  sigma_r_z ~ std_normal();

  r[1] ~ normal(0, r_prior_sd);
  sigma_rw ~ normal(0.1, 0.05);
  beta_rw ~ normal(0, 1);
  if (T > 1) {
    r[2:T] ~ normal(beta_rw * r[1:(T - 1)], sigma_rw);
  }

  lambda ~ gamma(nu / 2, nu / 2);
  y ~ normal(r[tt], sqrt(square(se) + square(sigma_r[tt]) ./ lambda));
}
