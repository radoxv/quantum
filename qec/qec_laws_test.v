module qec

import base.clock as bclock
import collections.bitset
import kernels.random
import observe
import quantum.stabilizer

fn check_syndrome_decode(dec &Decoder, syn &stabilizer.Syndrome, mut corr bitset.BitSet, expected &bitset.BitSet, expected_w int, expected_lp bool) !DecodeOutcome {
	out := dec.decode(syn, mut corr)!
	assert out.status == .converged
	assert out.correction_weight == expected_w
	assert corr.equals(expected)
	assert out.logical_flip == expected_lp
	return out
}

fn prepare_steane_err(steane &CodeSpec, q int, sector ErrorSector, mut err_bs bitset.BitSet) !bool {
	err_bs.clear()
	err_bs.set(q)!
	return steane.logical_parity(&err_bs, sector)!
}

fn check_steane_qubit(steane &CodeSpec, dec_x &Decoder, dec_z &Decoder, lp_x bool, lp_z bool, err_bs &bitset.BitSet, mut corr_x bitset.BitSet, mut corr_z bitset.BitSet) ! {
	// 1. Single X error on qubit q
	mut sx := steane.compute_syndrome(err_bs, .bit_flip_x)!
	defer {
		sx.destroy()
	}
	_ = check_syndrome_decode(dec_x, &sx, mut corr_x, err_bs, 1, lp_x)!

	// 2. Single Z error on qubit q
	mut sz := steane.compute_syndrome(err_bs, .phase_flip_z)!
	defer {
		sz.destroy()
	}
	_ = check_syndrome_decode(dec_z, &sz, mut corr_z, err_bs, 1, lp_z)!

	// 3. Single Y = X+Z error on qubit q (must correct BOTH sectors simultaneously)
	mut syx := steane.compute_syndrome(err_bs, .bit_flip_x)!
	defer {
		syx.destroy()
	}
	mut syz := steane.compute_syndrome(err_bs, .phase_flip_z)!
	defer {
		syz.destroy()
	}
	_ = check_syndrome_decode(dec_x, &syx, mut corr_x, err_bs, 1, lp_x)!
	_ = check_syndrome_decode(dec_z, &syz, mut corr_z, err_bs, 1, lp_z)!
}

fn verify_steane_21_pauli(steane &CodeSpec, dec_x &Decoder, dec_z &Decoder, mut err_bs bitset.BitSet, mut corr_x bitset.BitSet, mut corr_z bitset.BitSet) ! {
	for q in 0 .. 7 {
		lp_x := prepare_steane_err(steane, q, .bit_flip_x, mut err_bs)!
		lp_z := prepare_steane_err(steane, q, .phase_flip_z, mut err_bs)!
		check_steane_qubit(steane, dec_x, dec_z, lp_x, lp_z, &err_bs, mut corr_x, mut
			corr_z)!
	}
}

fn test_steane_713_corrects_all_21_single_pauli_errors() ! {
	mut steane := new_steane_code()!
	defer {
		steane.destroy()
	}
	mut dec_x := new_decoder(&steane, DecoderConfig{
		kind:             .steane_lookup
		sector:           .bit_flip_x
		max_iterations:   4
		max_shots:        64
		confidence_level: 0.95
		ci_method:        .wilson
	})!
	defer {
		dec_x.destroy()
	}
	mut dec_z := new_decoder(&steane, DecoderConfig{
		kind:             .steane_lookup
		sector:           .phase_flip_z
		max_iterations:   4
		max_shots:        64
		confidence_level: 0.95
		ci_method:        .wilson
	})!
	defer {
		dec_z.destroy()
	}

	mut err_bs := bitset.new_bit_set(7)!
	defer {
		err_bs.destroy()
	}
	mut corr_x := bitset.new_bit_set(7)!
	defer {
		corr_x.destroy()
	}
	mut corr_z := bitset.new_bit_set(7)!
	defer {
		corr_z.destroy()
	}

	verify_steane_21_pauli(&steane, &dec_x, &dec_z, mut err_bs, mut corr_x, mut corr_z)!
}

fn verify_steane_commutes(steane &CodeSpec, mut logical_op bitset.BitSet) ! {
	for q in 0 .. 7 {
		logical_op.set(q)!
	}
	sectors := [ErrorSector.bit_flip_x, .phase_flip_z]!
	for sector in sectors {
		mut syn := steane.compute_syndrome(&logical_op, sector)!
		assert syn.weight() == 0
		syn.destroy()
		assert steane.logical_parity(&logical_op, sector)!
	}
}

fn test_steane_checks_commute_with_logical_operator() ! {
	mut steane := new_steane_code()!
	defer {
		steane.destroy()
	}
	mut logical_op := bitset.new_bit_set(7)!
	defer {
		logical_op.destroy()
	}
	verify_steane_commutes(&steane, mut logical_op)!
}

fn verify_linearity(steane &CodeSpec, e1 &bitset.BitSet, e2 &bitset.BitSet, sum &bitset.BitSet, s1 &stabilizer.Syndrome, s2 &stabilizer.Syndrome, s_sum &stabilizer.Syndrome) ! {
	for i in 0 .. steane.num_checks() {
		assert s_sum.is_triggered(i)! == (s1.is_triggered(i)! != s2.is_triggered(i)!)
	}
	p1 := steane.logical_parity(e1, .bit_flip_x)!
	p2 := steane.logical_parity(e2, .bit_flip_x)!
	p_sum := steane.logical_parity(sum, .bit_flip_x)!
	assert p_sum == (p1 != p2)
}

fn setup_e1_e2(mut e1 bitset.BitSet, mut e2 bitset.BitSet) ! {
	e1.set(0)!
	e1.set(3)!
	e2.set(3)!
	e2.set(5)!
}

fn test_syndrome_and_logical_parity_linearity() ! {
	mut steane := new_steane_code()!
	defer {
		steane.destroy()
	}
	mut e1 := bitset.new_bit_set(7)!
	defer {
		e1.destroy()
	}
	mut e2 := bitset.new_bit_set(7)!
	defer {
		e2.destroy()
	}
	setup_e1_e2(mut e1, mut e2)!
	mut sum := e1.symmetric_difference(&e2)!
	defer {
		sum.destroy()
	}

	mut s1 := steane.compute_syndrome(&e1, .bit_flip_x)!
	defer {
		s1.destroy()
	}
	mut s2 := steane.compute_syndrome(&e2, .bit_flip_x)!
	defer {
		s2.destroy()
	}
	mut s_sum := steane.compute_syndrome(&sum, .bit_flip_x)!
	defer {
		s_sum.destroy()
	}
	verify_linearity(&steane, &e1, &e2, &sum, &s1, &s2, &s_sum)!
}

fn prepare_rep_mask(spec &CodeSpec, d int, mask int, mut err_bs bitset.BitSet) !(int, bool) {
	err_bs.clear()
	mut w := 0
	for q in 0 .. d {
		if (mask & (1 << q)) != 0 {
			err_bs.set(q)!
			w++
		}
	}
	lp := spec.logical_parity(&err_bs, .bit_flip_x)!
	return w, lp
}

fn check_rep_mask(spec &CodeSpec, dec &Decoder, d int, mask int, t int, mut err_bs bitset.BitSet, mut corr bitset.BitSet) ! {
	w, lp := prepare_rep_mask(spec, d, mask, mut err_bs)!
	if w > t {
		return
	}
	mut syn := spec.compute_syndrome(&err_bs, .bit_flip_x)!
	defer {
		syn.destroy()
	}
	_ = check_syndrome_decode(dec, &syn, mut corr, &err_bs, w, lp)!
}

fn check_rep_distance(d int) ! {
	mut spec := new_repetition_code(d)!
	defer {
		spec.destroy()
	}
	mut dec := new_decoder(&spec, DecoderConfig{
		kind:             .repetition_min_weight
		sector:           .bit_flip_x
		max_iterations:   4
		max_shots:        256
		confidence_level: 0.95
		ci_method:        .wilson
	})!
	defer {
		dec.destroy()
	}
	mut err_bs := bitset.new_bit_set(d)!
	defer {
		err_bs.destroy()
	}
	mut corr := bitset.new_bit_set(d)!
	defer {
		corr.destroy()
	}
	t := (d - 1) / 2
	total_masks := 1 << d
	for mask in 0 .. total_masks {
		check_rep_mask(&spec, &dec, d, mask, t, mut err_bs, mut corr)!
	}
}

fn test_repetition_corrects_all_up_to_t_errors() ! {
	distances := [3, 5, 7]!
	for d in distances {
		check_rep_distance(d)!
	}
}

fn build_rep_ler_fixture(spec &CodeSpec, d int, shots int, p f64, mut rng random.Rng, mut err_bs bitset.BitSet, mut syns []stabilizer.Syndrome, mut refs []bool) ! {
	for i in 0 .. shots {
		err_bs.clear()
		for q in 0 .. d {
			if rng.bernoulli(p)! {
				err_bs.set(q)!
			}
		}
		syn := spec.compute_syndrome(err_bs, .bit_flip_x)!
		syns << syn
		refs[i] = spec.logical_parity(err_bs, .bit_flip_x)!
	}
}

fn run_rep_ler(dec &Decoder, syns []stabilizer.Syndrome, refs []bool) !f64 {
	mut mc := bclock.new_manual_clock(bclock.now_utc(), 1000)!
	mclk := observe.manual_clock_ref(mc)!
	ler := dec.evaluate(syns, refs, mclk)!
	mc.destroy()
	return ler.rate
}

fn test_law_repetition_logical_error_suppression() ! {
	seed := random.seed_from_u64(20261212)
	mut rng := random.seeded(seed, .xoshiro256ss_v1)!
	shots := 500
	p := 0.08

	mut spec3 := new_repetition_code(3)!
	defer {
		spec3.destroy()
	}
	mut dec3 := new_decoder(&spec3, DecoderConfig{
		kind:             .repetition_min_weight
		sector:           .bit_flip_x
		max_iterations:   4
		max_shots:        shots
		confidence_level: 0.95
		ci_method:        .wilson
	})!
	defer {
		dec3.destroy()
	}
	mut syns3 := []stabilizer.Syndrome{cap: shots}
	unsafe {
		syns3.flags.set(.noslices)
	}
	defer {
		for mut s in syns3 {
			s.destroy()
		}
		unsafe {
			syns3.free()
		}
	}
	mut refs3 := []bool{len: shots, init: false}
	unsafe {
		refs3.flags.set(.noslices)
	}
	defer {
		unsafe {
			refs3.free()
		}
	}
	mut err3 := bitset.new_bit_set(3)!
	defer {
		err3.destroy()
	}
	build_rep_ler_fixture(&spec3, 3, shots, p, mut rng, mut err3, mut syns3, mut refs3)!
	rate_d3 := run_rep_ler(&dec3, syns3, refs3)!

	mut spec5 := new_repetition_code(5)!
	defer {
		spec5.destroy()
	}
	mut dec5 := new_decoder(&spec5, DecoderConfig{
		kind:             .repetition_min_weight
		sector:           .bit_flip_x
		max_iterations:   4
		max_shots:        shots
		confidence_level: 0.95
		ci_method:        .wilson
	})!
	defer {
		dec5.destroy()
	}
	mut syns5 := []stabilizer.Syndrome{cap: shots}
	unsafe {
		syns5.flags.set(.noslices)
	}
	defer {
		for mut s in syns5 {
			s.destroy()
		}
		unsafe {
			syns5.free()
		}
	}
	mut refs5 := []bool{len: shots, init: false}
	unsafe {
		refs5.flags.set(.noslices)
	}
	defer {
		unsafe {
			refs5.free()
		}
	}
	mut err5 := bitset.new_bit_set(5)!
	defer {
		err5.destroy()
	}
	build_rep_ler_fixture(&spec5, 5, shots, p, mut rng, mut err5, mut syns5, mut refs5)!
	rate_d5 := run_rep_ler(&dec5, syns5, refs5)!

	assert rate_d5 < rate_d3
}
