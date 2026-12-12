module noise

import base.errors
import kernels.random
import math

struct NoiseLawRng {
mut:
	s u64
}

fn (mut r NoiseLawRng) next_u64() u64 {
	r.s += u64(0x9e3779b97f4a7c15)
	mut z := r.s
	z = (z ^ (z >> 30)) * u64(0xbf58476d1ce4e5b9)
	z = (z ^ (z >> 27)) * u64(0x94d049bb133111eb)
	return z ^ (z >> 31)
}

fn (mut r NoiseLawRng) unit_f64() f64 {
	u := r.next_u64() >> 11
	return f64(u) / f64(u64(1) << 53)
}

fn test_law_all_standard_channels_satisfy_cptp() {
	mut rng := NoiseLawRng{
		s: 42
	}
	for _ in 0 .. 40 {
		p := rng.unit_f64()
		mut chs := [
			depolarizing(p) or {
				errors.destroy_error(err)
				assert false
				return
			},
			bit_flip(p) or {
				errors.destroy_error(err)
				assert false
				return
			},
			phase_flip(p) or {
				errors.destroy_error(err)
				assert false
				return
			},
			bit_phase_flip(p) or {
				errors.destroy_error(err)
				assert false
				return
			},
			amplitude_damping(p) or {
				errors.destroy_error(err)
				assert false
				return
			},
			phase_damping(p) or {
				errors.destroy_error(err)
				assert false
				return
			},
		]
		for ch in chs {
			res := ch.verify_cptp(1e-12) or {
				errors.destroy_error(err)
				unsafe { chs.free() }
				assert false
				return
			}
			assert res < 1e-12
		}
		unsafe { chs.free() }
	}
}

fn test_law_proportion_ci_containment_and_monotonicity() {
	mut ns := [u64(1), u64(5), u64(25), u64(100)]
	defer {
		unsafe { ns.free() }
	}
	for n in ns {
		for k in u64(0) .. n + 1 {
			w := proportion_ci(k, n, 0.95, .wilson) or {
				errors.destroy_error(err)
				assert false
				return
			}
			cp := proportion_ci(k, n, 0.95, .clopper_pearson_approx) or {
				errors.destroy_error(err)
				assert false
				return
			}
			nw := proportion_ci(k, n, 0.95, .normal_wald) or {
				errors.destroy_error(err)
				assert false
				return
			}
			mut cis := [w, cp, nw]
			for ci in cis {
				assert ci.lower >= 0.0
				assert ci.lower <= ci.estimate + 1e-15
				assert ci.estimate <= ci.upper + 1e-15
				assert ci.upper <= 1.0
			}
			unsafe { cis.free() }
			// Conservative bound is at least as wide as Wilson
			assert cp.lower <= w.lower + 1e-12
			assert cp.upper >= w.upper - 1e-12
		}
	}
}

fn test_law_readout_mitigation_exact_inverse_and_zne_linearity() {
	mut rng := NoiseLawRng{
		s: 1337
	}
	for _ in 0 .. 30 {
		true_p1 := rng.unit_f64()
		p01 := rng.unit_f64() * 0.2
		p10 := rng.unit_f64() * 0.2
		obs := p01 * (1.0 - true_p1) + (1.0 - p10) * true_p1
		res := mitigate_readout_1q(obs, p01, p10, 0.01, 1e-6) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert math.abs(res.mitigated_estimate - true_p1) < 1e-11

		// Linear ZNE exactness for any affine f(s) = a + b*s
		a := rng.unit_f64() * 2.0 - 1.0
		b := rng.unit_f64() * 0.5 - 0.25
		s1 := 1.0 + rng.unit_f64()
		s2 := s1 + 0.5 + rng.unit_f64() * 2.0
		zne := extrapolate_zne_linear(s1, a + b * s1, 0.01, s2, a + b * s2, 0.02) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert math.abs(zne.mitigated_estimate - a) < 1e-11
	}
}

fn test_law_wilson_empirical_coverage() ! {
	seed := random.seed_from_u64(20261212)
	mut rng := random.seeded(seed, .xoshiro256ss_v1)!
	trials := u64(100)
	p_true := 0.3
	conf := 0.95
	num_experiments := 400
	mut covered := 0
	for _ in 0 .. num_experiments {
		mut successes := u64(0)
		for _ in 0 .. int(trials) {
			if rng.bernoulli(p_true)! {
				successes++
			}
		}
		ci := proportion_ci(successes, trials, conf, .wilson)!
		if ci.lower <= p_true && p_true <= ci.upper {
			covered++
		}
	}
	coverage := f64(covered) / f64(num_experiments)
	assert coverage >= 0.91 && coverage <= 0.99
}
