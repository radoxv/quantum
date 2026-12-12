module estimate

import base.errors
import math
import quantum

fn test_law_monotonic_in_physical_error_rate() {
	mut a := new_assumptions(AssumptionsConfig{
		version:                   'law-v1'
		rotation_synthesis_factor: 3.0
		routing_overhead_factor:   1.25
		sensitivity_delta_rel:     0.1
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		a.destroy()
	}
	logical := LogicalResources{
		logical_qubits: 20
		t_count:        500
		rotation_count: 20
		total_depth:    200
		t_depth:        50
	}
	budget := ErrorBudget{
		total:     0.01
		logical:   0.004
		t_states:  0.003
		rotations: 0.003
	}
	mut rates := [0.0002, 0.0005, 0.001, 0.003, 0.006]
	defer {
		unsafe { rates.free() }
	}
	mut prev_d := 0
	mut prev_q := 0.0
	mut prev_rt := 0.0
	for p in rates {
		model := PhysicalModel{
			scheme:                     .surface_code_planar
			physical_error_rate:        p
			threshold_error_rate:       0.01
			cycle_time_ns:              1000
			prefactor:                  0.1
			magic_state_factory_qubits: 1000
			magic_state_factory_cycles: 10
		}
		mut est := estimate_resources(logical, budget, model, &a) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert est.physical_qubits.is_valid()
		assert est.runtime_ns.is_valid()
		assert est.code_distance >= prev_d
		assert est.physical_qubits.nominal >= prev_q
		assert est.runtime_ns.nominal >= prev_rt
		prev_d = est.code_distance
		prev_q = est.physical_qubits.nominal
		prev_rt = est.runtime_ns.nominal
		est.destroy()
	}
}

fn test_law_non_inverting_intervals_near_threshold() {
	mut deltas := [0.01, 0.05, 0.1, 0.25, 0.45]
	defer {
		unsafe { deltas.free() }
	}
	mut fracs := [0.1, 0.5, 0.9, 0.99, 0.999]
	defer {
		unsafe { fracs.free() }
	}
	logical := LogicalResources{
		logical_qubits: 1
		t_count:        1
		total_depth:    1
	}
	budget := ErrorBudget{
		total:     0.9
		logical:   0.5
		t_states:  0.1
		rotations: 0.1
	}
	p_th := 0.01
	for d in deltas {
		mut a := new_assumptions(AssumptionsConfig{
			version:                   'law-sens'
			rotation_synthesis_factor: 3.0
			routing_overhead_factor:   1.2
			sensitivity_delta_rel:     d
		}) or {
			errors.destroy_error(err)
			assert false
			return
		}
		for f in fracs {
			model := PhysicalModel{
				scheme:                     .surface_code_planar
				physical_error_rate:        p_th * f
				threshold_error_rate:       p_th
				cycle_time_ns:              500
				prefactor:                  1e-3
				magic_state_factory_qubits: 500
				magic_state_factory_cycles: 1
			}
			mut est := estimate_resources(logical, budget, model, &a) or {
				errors.destroy_error(err)
				a.destroy()
				assert false
				return
			}
			assert est.physical_qubits.is_valid()
			assert est.runtime_ns.is_valid()
			assert est.physical_qubits.low <= est.physical_qubits.nominal
			assert est.physical_qubits.nominal <= est.physical_qubits.high
			assert est.runtime_ns.low <= est.runtime_ns.nominal
			assert est.runtime_ns.nominal <= est.runtime_ns.high
			assert math.is_finite(est.sensitivity_d_qubits_dp)
			assert est.sensitivity_d_qubits_dp >= 0.0
			est.destroy()
		}
		a.destroy()
	}
}

fn test_law_budget_monotonicity_all_three_components() {
	mut a := new_assumptions(AssumptionsConfig{
		version:                   'law-budget'
		rotation_synthesis_factor: 3.0
		routing_overhead_factor:   1.2
		sensitivity_delta_rel:     0.1
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		a.destroy()
	}
	logical := LogicalResources{
		logical_qubits: 16
		t_count:        100
		rotation_count: 50
		total_depth:    150
	}
	model := PhysicalModel{
		scheme:                     .surface_code_planar
		physical_error_rate:        0.001
		threshold_error_rate:       0.01
		cycle_time_ns:              1000
		prefactor:                  0.1
		magic_state_factory_qubits: 1000
		magic_state_factory_cycles: 10
	}
	loose := ErrorBudget{
		total:     0.5
		logical:   0.1
		t_states:  0.1
		rotations: 0.1
	}
	tight_logical := ErrorBudget{
		total:     0.5
		logical:   1e-9
		t_states:  0.1
		rotations: 0.1
	}
	tight_t := ErrorBudget{
		total:     0.5
		logical:   0.1
		t_states:  1e-9
		rotations: 0.1
	}
	tight_rot := ErrorBudget{
		total:     0.5
		logical:   0.1
		t_states:  0.1
		rotations: 1e-9
	}
	mut e_base := estimate_resources(logical, loose, model, &a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		e_base.destroy()
	}
	mut e_log := estimate_resources(logical, tight_logical, model, &a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		e_log.destroy()
	}
	mut e_t := estimate_resources(logical, tight_t, model, &a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		e_t.destroy()
	}
	mut e_rot := estimate_resources(logical, tight_rot, model, &a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		e_rot.destroy()
	}
	assert e_log.code_distance >= e_base.code_distance
	assert e_log.physical_qubits.nominal >= e_base.physical_qubits.nominal
	assert e_t.physical_qubits.nominal >= e_base.physical_qubits.nominal
	assert e_t.runtime_ns.nominal >= e_base.runtime_ns.nominal
	assert e_rot.total_t_states >= e_base.total_t_states
	assert e_rot.physical_qubits.nominal >= e_base.physical_qubits.nominal
}

fn test_law_extract_logical_resources_invariants() {
	lim := quantum.preset_circuit_limits(4, 32) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut c := quantum.new_circuit(3, 1, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c.destroy()
	}
	q0 := c.qubit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	q1 := c.qubit(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	q2 := c.qubit(2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.h(q0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.cx(q0, q1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.ccx(q0, q1, q2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	lr := extract_logical_resources(&c) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert lr.total_depth >= lr.t_depth
	assert lr.logical_qubits == c.num_qubits()
	assert lr.t_count == 7 && lr.clifford_count == 10 && lr.t_depth == 4 && lr.rotation_count == 0
}
