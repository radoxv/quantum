module main

import base.errors
import drift_v
import math
import quantum
import quantum.estimate
import x.json2

fn make_drift_assumptions(version string) !estimate.Assumptions {
	return estimate.new_assumptions(estimate.AssumptionsConfig{
		version:                   version
		rotation_synthesis_factor: 3.0
		routing_overhead_factor:   1.25
		sensitivity_delta_rel:     0.1
	})
}

fn run_estimate_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	mut ok := true
	mut err_code := ''
	mut category := ''
	mut status := ''
	mut int_out := i64(0)
	mut int_sec := i64(0)
	mut bool_out := false
	mut bool_sec := false
	mut float_out := f64(0.0)
	mut text_out := ''
	observed_writes := []string{}

	match op {
		'estimate_surface_nominal' {
			mut a := make_drift_assumptions('qest-nominal')!
			defer {
				a.destroy()
			}
			logical := estimate.LogicalResources{
				logical_qubits: 10
				t_count:        100
				total_depth:    100
				t_depth:        50
			}
			budget := estimate.ErrorBudget{
				total:     0.01
				logical:   0.004
				t_states:  0.003
				rotations: 0.003
			}
			model := estimate.PhysicalModel{
				scheme:                     .surface_code_planar
				physical_error_rate:        0.001
				threshold_error_rate:       0.01
				cycle_time_ns:              1000
				prefactor:                  0.1
				magic_state_factory_qubits: 1200
				magic_state_factory_cycles: 15
			}
			mut est := estimate.estimate_resources(logical, budget, model, &a)!
			defer {
				est.destroy()
			}
			int_out = i64(est.code_distance)
			bool_out = est.code_distance == 11
				&& math.abs(est.physical_qubits.nominal - 7825.0) < 1e-12
				&& est.physical_qubits.is_valid() && est.runtime_ns.is_valid()
				&& est.physical_qubits.low <= est.physical_qubits.nominal
				&& est.physical_qubits.nominal <= est.physical_qubits.high
			bool_sec = estimate.is_hardware_forecast()
		}
		'estimate_extract_logical' {
			lim := quantum.preset_circuit_limits(4, 16)!
			mut c := quantum.new_circuit(2, 0, lim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			q1 := c.qubit(1)!
			c.h(q0)!
			c.cx(q0, q1)!
			c.h(q1)!
			c.t(q0)!
			c.tdg(q1)!
			c.rx(q0, 0.5)!
			lr := estimate.extract_logical_resources(&c)!
			int_out = i64(lr.t_count)
			int_sec = i64(lr.clifford_count)
			bool_out = lr.rotation_count == 1 && lr.total_depth >= 3
		}
		'estimate_above_threshold' {
			p := ctx.when_any(case_id, 'float_input')!.f64()
			p_th := ctx.when_any(case_id, 'float_arg')!.f64()
			model := estimate.PhysicalModel{
				scheme:                     .surface_code_planar
				physical_error_rate:        p
				threshold_error_rate:       p_th
				cycle_time_ns:              1000
				prefactor:                  0.1
				magic_state_factory_qubits: 1200
				magic_state_factory_cycles: 15
			}
			if _ := model.validate() {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'estimate_budget_sum_exceeds_total' {
			budget := estimate.ErrorBudget{
				total:     0.01
				logical:   0.005
				t_states:  0.004
				rotations: 0.002
			}
			if _ := budget.validate() {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'estimate_unset_scheme' {
			model := estimate.PhysicalModel{
				scheme:                     .unset
				physical_error_rate:        0.001
				threshold_error_rate:       0.01
				cycle_time_ns:              1000
				prefactor:                  0.1
				magic_state_factory_qubits: 1200
				magic_state_factory_cycles: 15
			}
			if _ := model.validate() {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'estimate_monotonic_error_rate' {
			p1 := ctx.when_any(case_id, 'float_input')!.f64()
			p2 := ctx.when_any(case_id, 'float_arg')!.f64()
			mut a := make_drift_assumptions('qest-mono-p')!
			defer {
				a.destroy()
			}
			logical := estimate.LogicalResources{
				logical_qubits: 10
				t_count:        100
				total_depth:    100
			}
			budget := estimate.ErrorBudget{
				total:     0.01
				logical:   0.004
				t_states:  0.003
				rotations: 0.003
			}
			m1 := estimate.PhysicalModel{
				scheme:                     .surface_code_planar
				physical_error_rate:        p1
				threshold_error_rate:       0.01
				cycle_time_ns:              1000
				prefactor:                  0.1
				magic_state_factory_qubits: 1200
				magic_state_factory_cycles: 15
			}
			m2 := estimate.PhysicalModel{
				scheme:                     .surface_code_planar
				physical_error_rate:        p2
				threshold_error_rate:       0.01
				cycle_time_ns:              1000
				prefactor:                  0.1
				magic_state_factory_qubits: 1200
				magic_state_factory_cycles: 15
			}
			mut e1 := estimate.estimate_resources(logical, budget, m1, &a)!
			defer {
				e1.destroy()
			}
			mut e2 := estimate.estimate_resources(logical, budget, m2, &a)!
			defer {
				e2.destroy()
			}
			int_out = i64(e2.code_distance - e1.code_distance)
			bool_out = e2.code_distance > e1.code_distance
				&& e2.physical_qubits.nominal > e1.physical_qubits.nominal
			bool_sec = int_out > 0
		}
		'estimate_monotonic_budget' {
			mut a := make_drift_assumptions('qest-mono-b')!
			defer {
				a.destroy()
			}
			logical := estimate.LogicalResources{
				logical_qubits: 12
				t_count:        100
				rotation_count: 50
				total_depth:    150
			}
			model := estimate.PhysicalModel{
				scheme:                     .surface_code_planar
				physical_error_rate:        0.001
				threshold_error_rate:       0.01
				cycle_time_ns:              1000
				prefactor:                  0.1
				magic_state_factory_qubits: 1200
				magic_state_factory_cycles: 15
			}
			loose := estimate.ErrorBudget{
				total:     0.5
				logical:   0.1
				t_states:  0.1
				rotations: 0.1
			}
			tight_l := estimate.ErrorBudget{
				total:     0.5
				logical:   1e-9
				t_states:  0.1
				rotations: 0.1
			}
			tight_t := estimate.ErrorBudget{
				total:     0.5
				logical:   0.1
				t_states:  1e-9
				rotations: 0.1
			}
			tight_r := estimate.ErrorBudget{
				total:     0.5
				logical:   0.1
				t_states:  0.1
				rotations: 1e-9
			}
			mut eb := estimate.estimate_resources(logical, loose, model, &a)!
			defer {
				eb.destroy()
			}
			mut el := estimate.estimate_resources(logical, tight_l, model, &a)!
			defer {
				el.destroy()
			}
			mut et := estimate.estimate_resources(logical, tight_t, model, &a)!
			defer {
				et.destroy()
			}
			mut er := estimate.estimate_resources(logical, tight_r, model, &a)!
			defer {
				er.destroy()
			}
			l_ok := el.physical_qubits.nominal > eb.physical_qubits.nominal
			t_ok := et.physical_qubits.nominal > eb.physical_qubits.nominal
			r_ok := er.total_t_states > eb.total_t_states
				&& er.physical_qubits.nominal >= eb.physical_qubits.nominal
			bool_out = l_ok && t_ok && r_ok
		}
		'estimate_near_threshold_no_invert' {
			mut a := make_drift_assumptions('qest-near-th')!
			defer {
				a.destroy()
			}
			logical := estimate.LogicalResources{
				logical_qubits: 1
				t_count:        1
				total_depth:    1
			}
			budget := estimate.ErrorBudget{
				total:     0.9
				logical:   0.5
				t_states:  0.1
				rotations: 0.1
			}
			p_th := 0.01
			model := estimate.PhysicalModel{
				scheme:                     .surface_code_planar
				physical_error_rate:        0.999 * p_th
				threshold_error_rate:       p_th
				cycle_time_ns:              1000
				prefactor:                  1e-3
				magic_state_factory_qubits: 1200
				magic_state_factory_cycles: 1
			}
			mut est := estimate.estimate_resources(logical, budget, model, &a)!
			defer {
				est.destroy()
			}
			bool_out = est.physical_qubits.is_valid() && est.runtime_ns.is_valid()
				&& est.physical_qubits.low <= est.physical_qubits.nominal
				&& est.physical_qubits.nominal <= est.physical_qubits.high
		}
		'estimate_nan_assumption' {
			if _ := estimate.new_assumptions(estimate.AssumptionsConfig{
				version:                   'qest-nan'
				rotation_synthesis_factor: math.nan()
				routing_overhead_factor:   1.25
				sensitivity_delta_rel:     0.1
			}) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'estimate_distance_limit_exceeded' {
			mut a := make_drift_assumptions('qest-limit')!
			defer {
				a.destroy()
			}
			logical := estimate.LogicalResources{
				logical_qubits: 100
				t_count:        1000
				total_depth:    1000
			}
			budget := estimate.ErrorBudget{
				total:     0.01
				logical:   1e-15
				t_states:  0.003
				rotations: 0.003
			}
			model := estimate.PhysicalModel{
				scheme:                     .surface_code_planar
				physical_error_rate:        0.009999
				threshold_error_rate:       0.01
				cycle_time_ns:              1000
				prefactor:                  1.0
				magic_state_factory_qubits: 1200
				magic_state_factory_cycles: 15
			}
			if mut est := estimate.estimate_resources(logical, budget, model, &a) {
				est.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'estimate_floquet_version' {
			ver := ctx.when_str(case_id, 'text_arg')!
			mut a := make_drift_assumptions(ver)!
			defer {
				a.destroy()
			}
			logical := estimate.LogicalResources{
				logical_qubits: 10
				t_count:        50
				total_depth:    50
			}
			budget := estimate.ErrorBudget{
				total:     0.01
				logical:   0.004
				t_states:  0.003
				rotations: 0.003
			}
			planar := estimate.PhysicalModel{
				scheme:                     .surface_code_planar
				physical_error_rate:        0.001
				threshold_error_rate:       0.01
				cycle_time_ns:              1000
				prefactor:                  0.1
				magic_state_factory_qubits: 1200
				magic_state_factory_cycles: 15
			}
			floquet := estimate.PhysicalModel{
				scheme:                     .floquet_honeycomb
				physical_error_rate:        0.001
				threshold_error_rate:       0.01
				cycle_time_ns:              1000
				prefactor:                  0.1
				magic_state_factory_qubits: 1200
				magic_state_factory_cycles: 15
			}
			mut ep := estimate.estimate_resources(logical, budget, planar, &a)!
			defer {
				ep.destroy()
			}
			mut ef := estimate.estimate_resources(logical, budget, floquet, &a)!
			defer {
				ef.destroy()
			}
			text_out = ef.assumptions_version().clone()
			bool_out = ef.code_distance == ep.code_distance
				&& ef.physical_qubits_per_logical == u64(4) * u64(ef.code_distance) * u64(ef.code_distance)
				&& ef.physical_qubits_per_logical == ep.physical_qubits_per_logical * 2
		}
		else {
			return error('unsupported operation: ${op}')
		}
	}

	mut obs_map := map[string]json2.Any{}
	obs_map['ok'] = json2.Any(ok)
	obs_map['error_code'] = json2.Any(err_code)
	obs_map['category'] = json2.Any(category)
	obs_map['status'] = json2.Any(status)
	obs_map['int_output'] = json2.Any(int_out)
	obs_map['int_secondary'] = json2.Any(int_sec)
	obs_map['bool_output'] = json2.Any(bool_out)
	obs_map['bool_secondary'] = json2.Any(bool_sec)
	obs_map['float_output'] = json2.Any(float_out)
	obs_map['text_output'] = json2.Any(text_out)
	obs := json2.Any(obs_map).json_str()
	defer {
		unsafe {
			obs.free()
			if err_code != '' {
				err_code.free()
			}
			if text_out != '' {
				text_out.free()
			}
		}
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		ctx.record_observation_with_writes(case_id, payload, observed_writes)
	}
}

fn test_quantum_estimate_contract() ! {
	cases := [
		'surface-code-estimate-ordered-interval',
		'extract-logical-resources-counts-t-and-clifford',
		'above-threshold-physical-rate-rejected',
		'error-budget-sum-exceeds-total-rejected',
		'unset-qec-scheme-fails-closed',
		'monotonic-in-physical-error-rate',
		'monotonic-in-all-three-error-budget-components',
		'near-threshold-sensitivity-never-inverts',
		'non-finite-assumption-rejected',
		'distance-ceiling-exceeded-fails-closed',
		'floquet-scheme-and-assumptions-version-preserved',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'quantum-estimate'
		test:     'tools.drift.tests.quantum_estimate_drift_test#test_quantum_estimate_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_estimate_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
