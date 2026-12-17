// Module compile implements the V6 `quantum.compile` surface: hardware coupling
// Topology graphs, bijective Layout mappings, BasisGateSet lowering targets,
// calibrated CostModel metrics, optimization passes, and shortest-path SWAP routing.
module compile

import base.errors
import math
import memory
import quantum

// Local stable error codes for quantum.compile (210400..210499).
pub const err_invalid_config = 210401
pub const err_uninitialized = 210402
pub const err_out_of_bounds = 210403
pub const err_invalid_layout = 210404
pub const err_disconnected_topology = 210405
pub const err_unsupported_gate_lowering = 210406
pub const err_limit_exceeded = 210407
pub const err_invalid_edge = 210408

// max_topology_qubits caps dense adjacency-matrix allocation (n*n bytes) in Topology.
pub const max_topology_qubits = 4096

// CouplingMode specifies whether hardware edges are bidirectional or directed.
// Zero value .unset fails closed.
pub enum CouplingMode {
	unset
	undirected
	directed
}

// PassKind selects one circuit compilation pass. Zero value .unset fails closed.
pub enum PassKind {
	unset
	cancel_inverses
	merge_rotations
	decompose_to_basis
	route_swaps
}

// Topology represents a bounded physical qubit coupling graph.
// Single owner; call destroy() idempotently under -gc none.
pub struct Topology {
	n_qubits    int
	cpl_mode    CouplingMode
	initialized bool
mut:
	adj   []u8
	edges int
}

// new_topology allocates an empty n-qubit hardware Topology with explicit CouplingMode.
pub fn new_topology(num_qubits int, mode CouplingMode) !Topology {
	if mode == .unset || num_qubits <= 0 || num_qubits > max_topology_qubits {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid topology configuration')
	}
	bytes_u64 := memory.checked_mul_u64(u64(num_qubits), u64(num_qubits)) or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'topology adjacency size overflow')
	}
	if bytes_u64 > u64(max_int) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'topology adjacency size exceeds max_int')
	}
	mut adj := []u8{len: int(bytes_u64)}
	unsafe {
		adj.flags.set(.noslices)
	}
	return Topology{
		n_qubits:    num_qubits
		cpl_mode:    mode
		initialized: true
		adj:         adj
		edges:       0
	}
}

// line_topology constructs an undirected linear chain 0-1-...-(n-1).
pub fn line_topology(num_qubits int) !Topology {
	if num_qubits < 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'line_topology requires num_qubits >= 1')
	}
	mut t := new_topology(num_qubits, .undirected)!
	for i in 0 .. num_qubits - 1 {
		t.add_edge(i, i + 1) or {
			t.destroy()
			return err
		}
	}
	return t
}

// ring_topology constructs an undirected cycle 0-1-...-(n-1)-0 (requires num_qubits >= 3).
pub fn ring_topology(num_qubits int) !Topology {
	if num_qubits < 3 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'ring_topology requires num_qubits >= 3')
	}
	mut t := new_topology(num_qubits, .undirected)!
	for i in 0 .. num_qubits {
		t.add_edge(i, (i + 1) % num_qubits) or {
			t.destroy()
			return err
		}
	}
	return t
}

// is_valid reports whether t is initialized and not destroyed.
pub fn (t &Topology) is_valid() bool {
	return t.initialized && t.n_qubits > 0
}

// num_qubits returns the number of physical qubits in t.
pub fn (t &Topology) num_qubits() int {
	return t.n_qubits
}

// mode returns the CouplingMode of t.
pub fn (t &Topology) mode() CouplingMode {
	return t.cpl_mode
}

// edge_count returns the number of edges registered in t.
pub fn (t &Topology) edge_count() int {
	return t.edges
}

// add_edge inserts coupling edge (u, v); rejects self-loops, OOB, and duplicates atomically.
pub fn (mut t Topology) add_edge(u int, v int) ! {
	if !t.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'topology is uninitialized')
	}
	if u < 0 || u >= t.n_qubits || v < 0 || v >= t.n_qubits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'topology qubit index out of bounds')
	}
	if u == v {
		return errors.new_literal(err_invalid_edge, .invalid_input, 'self-loop edge is invalid')
	}
	idx := u * t.n_qubits + v
	if t.adj[idx] != 0 {
		return errors.new_literal(err_invalid_edge, .invalid_input, 'duplicate topology edge')
	}
	t.adj[idx] = 1
	if t.cpl_mode == .undirected {
		t.adj[v * t.n_qubits + u] = 1
	}
	t.edges++
}

// are_connected reports whether u can couple directly to v under t.mode().
pub fn (t &Topology) are_connected(u int, v int) !bool {
	if !t.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'topology is uninitialized')
	}
	if u < 0 || u >= t.n_qubits || v < 0 || v >= t.n_qubits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'topology qubit index out of bounds')
	}
	return t.adj[u * t.n_qubits + v] != 0
}

// shortest_path_distance computes the BFS hop distance between u and v, or fails if disconnected.
pub fn (t &Topology) shortest_path_distance(u int, v int) !int {
	if !t.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'topology is uninitialized')
	}
	if u < 0 || u >= t.n_qubits || v < 0 || v >= t.n_qubits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'topology qubit index out of bounds')
	}
	if u == v {
		return 0
	}
	mut dist := []int{len: t.n_qubits, init: -1}
	mut queue := []int{len: t.n_qubits}
	unsafe {
		dist.flags.set(.noslices)
		queue.flags.set(.noslices)
	}
	defer {
		unsafe {
			dist.free()
			queue.free()
		}
	}
	mut head := 0
	mut tail := 0
	dist[u] = 0
	queue[tail] = u
	tail++
	for head < tail {
		cur := queue[head]
		head++
		row := cur * t.n_qubits
		for nxt in 0 .. t.n_qubits {
			if t.adj[row + nxt] != 0 && dist[nxt] == -1 {
				dist[nxt] = dist[cur] + 1
				if nxt == v {
					return dist[nxt]
				}
				queue[tail] = nxt
				tail++
			}
		}
	}
	return errors.new_literal(err_disconnected_topology, .conflict, 'no path between qubits on topology')
}

// is_connected_graph reports whether every qubit is reachable from qubit 0.
pub fn (t &Topology) is_connected_graph() bool {
	if !t.is_valid() || t.adj.len != t.n_qubits * t.n_qubits {
		return false
	}
	if t.n_qubits == 1 {
		return true
	}
	mut visited := []u8{len: t.n_qubits}
	mut queue := []int{len: t.n_qubits}
	unsafe {
		visited.flags.set(.noslices)
		queue.flags.set(.noslices)
	}
	defer {
		unsafe {
			visited.free()
			queue.free()
		}
	}
	mut head := 0
	mut tail := 0
	visited[0] = 1
	queue[tail] = 0
	tail++
	for head < tail {
		cur := queue[head]
		head++
		row := cur * t.n_qubits
		for nxt in 0 .. t.n_qubits {
			if t.adj[row + nxt] != 0 && visited[nxt] == 0 {
				visited[nxt] = 1
				queue[tail] = nxt
				tail++
			}
		}
	}
	if tail != t.n_qubits {
		return false
	}
	if t.cpl_mode == .directed {
		for i in 0 .. t.n_qubits {
			visited[i] = 0
		}
		head = 0
		tail = 0
		visited[0] = 1
		queue[tail] = 0
		tail++
		for head < tail {
			cur := queue[head]
			head++
			for nxt in 0 .. t.n_qubits {
				if t.adj[nxt * t.n_qubits + cur] != 0 && visited[nxt] == 0 {
					visited[nxt] = 1
					queue[tail] = nxt
					tail++
				}
			}
		}
		if tail != t.n_qubits {
			return false
		}
	}
	return true
}

// validate checks structural integrity of t.
pub fn (t &Topology) validate() ! {
	if !t.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'topology is uninitialized')
	}
	if t.cpl_mode == .unset || t.n_qubits <= 0 || t.n_qubits > max_topology_qubits {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid topology configuration')
	}
	if t.adj.len != t.n_qubits * t.n_qubits {
		return errors.new_literal(err_invalid_config, .invalid_input, 'corrupted topology adjacency matrix')
	}
	for i in 0 .. t.n_qubits {
		if t.adj[i * t.n_qubits + i] != 0 {
			return errors.new_literal(err_invalid_edge, .invalid_input, 'topology contains self-loop')
		}
		if t.cpl_mode == .undirected {
			for j in i + 1 .. t.n_qubits {
				if t.adj[i * t.n_qubits + j] != t.adj[j * t.n_qubits + i] {
					return errors.new_literal(err_invalid_config, .invalid_input, 'undirected topology adjacency is asymmetric')
				}
			}
		}
	}
}

// clone creates an independent owned copy of t.
pub fn (t &Topology) clone() !Topology {
	t.validate()!
	mut adj_copy := []u8{len: t.adj.len}
	unsafe {
		adj_copy.flags.set(.noslices)
	}
	for i in 0 .. t.adj.len {
		adj_copy[i] = t.adj[i]
	}
	return Topology{
		n_qubits:    t.n_qubits
		cpl_mode:    t.cpl_mode
		initialized: true
		adj:         adj_copy
		edges:       t.edges
	}
}

// destroy releases owned adjacency storage idempotently under -gc none.
pub fn (mut t Topology) destroy() {
	unsafe {
		t.adj.free()
	}
	t = Topology{}
}

// BasisGateSet declares which unitary gates are natively supported by a target.
// Zero value fails validate() closed (no gates enabled).
pub struct BasisGateSet {
pub:
	allow_id    bool
	allow_x     bool
	allow_y     bool
	allow_z     bool
	allow_h     bool
	allow_s     bool
	allow_sdg   bool
	allow_t     bool
	allow_tdg   bool
	allow_sx    bool
	allow_rx    bool
	allow_ry    bool
	allow_rz    bool
	allow_phase bool
	allow_u3    bool
	allow_cx    bool
	allow_cy    bool
	allow_cz    bool
	allow_swap  bool
	allow_ccx   bool
}

// validate ensures at least one native gate is enabled.
pub fn (b BasisGateSet) validate() ! {
	has_any := b.allow_id || b.allow_x || b.allow_y || b.allow_z || b.allow_h || b.allow_s
		|| b.allow_sdg || b.allow_t || b.allow_tdg || b.allow_sx || b.allow_rx || b.allow_ry
		|| b.allow_rz || b.allow_phase || b.allow_u3 || b.allow_cx || b.allow_cy || b.allow_cz
		|| b.allow_swap || b.allow_ccx
	if !has_any {
		return errors.new_literal(err_invalid_config, .invalid_input, 'basis gate set must enable at least one gate')
	}
}

// supports reports whether kind is natively permitted by b (reset/barrier/measure pass through).
pub fn (b BasisGateSet) supports(kind quantum.GateKind) bool {
	return match kind {
		.unset { false }
		.reset, .barrier, .measure { true }
		.id { b.allow_id }
		.x { b.allow_x }
		.y { b.allow_y }
		.z { b.allow_z }
		.h { b.allow_h }
		.s { b.allow_s }
		.sdg { b.allow_sdg }
		.t { b.allow_t }
		.tdg { b.allow_tdg }
		.sx { b.allow_sx }
		.rx { b.allow_rx }
		.ry { b.allow_ry }
		.rz { b.allow_rz }
		.phase { b.allow_phase }
		.u3 { b.allow_u3 }
		.cx { b.allow_cx }
		.cy { b.allow_cy }
		.cz { b.allow_cz }
		.swap { b.allow_swap }
		.ccx { b.allow_ccx }
	}
}

// preset_basis_clifford_t returns the canonical {H, S, Sdg, T, Tdg, X, Y, Z, CX} gate set.
pub fn preset_basis_clifford_t() BasisGateSet {
	return BasisGateSet{
		allow_x:   true
		allow_y:   true
		allow_z:   true
		allow_h:   true
		allow_s:   true
		allow_sdg: true
		allow_t:   true
		allow_tdg: true
		allow_cx:  true
	}
}

// preset_basis_rz_sx_cx returns the hardware-native {RZ, SX, X, CX} gate set.
pub fn preset_basis_rz_sx_cx() BasisGateSet {
	return BasisGateSet{
		allow_x:  true
		allow_sx: true
		allow_rz: true
		allow_cx: true
	}
}

// Layout stores a bijective mapping between logical and physical qubit indices.
// Single owner; call destroy() idempotently under -gc none.
pub struct Layout {
	n_qubits    int
	initialized bool
mut:
	l2p []int
	p2l []int
}

// new_layout constructs a Layout from a permutation logical_to_physical of 0..n-1.
pub fn new_layout(logical_to_physical []int) !Layout {
	n := logical_to_physical.len
	if n < 1 {
		return errors.new_literal(err_invalid_layout, .invalid_input, 'layout must map at least 1 qubit')
	}
	mut l2p := []int{len: n}
	mut p2l := []int{len: n, init: -1}
	unsafe {
		l2p.flags.set(.noslices)
		p2l.flags.set(.noslices)
	}
	mut ok := false
	defer {
		if !ok {
			unsafe {
				l2p.free()
				p2l.free()
			}
		}
	}
	for i in 0 .. n {
		p := logical_to_physical[i]
		if p < 0 || p >= n || p2l[p] != -1 {
			return errors.new_literal(err_invalid_layout, .invalid_input, 'layout mapping is not a bijection')
		}
		l2p[i] = p
		p2l[p] = i
	}
	ok = true
	return Layout{
		n_qubits:    n
		initialized: true
		l2p:         l2p
		p2l:         p2l
	}
}

// identity_layout constructs the identity bijection i -> i over num_qubits >= 1.
pub fn identity_layout(num_qubits int) !Layout {
	if num_qubits < 1 {
		return errors.new_literal(err_invalid_layout, .invalid_input, 'identity_layout requires num_qubits >= 1')
	}
	mut l2p := []int{len: num_qubits}
	mut p2l := []int{len: num_qubits}
	unsafe {
		l2p.flags.set(.noslices)
		p2l.flags.set(.noslices)
	}
	for i in 0 .. num_qubits {
		l2p[i] = i
		p2l[i] = i
	}
	return Layout{
		n_qubits:    num_qubits
		initialized: true
		l2p:         l2p
		p2l:         p2l
	}
}

// is_valid reports whether l is initialized and bijective.
pub fn (l &Layout) is_valid() bool {
	return l.initialized && l.n_qubits > 0
}

// num_qubits returns the number of qubits mapped by l.
pub fn (l &Layout) num_qubits() int {
	return l.n_qubits
}

// physical_of returns the physical qubit currently holding logical qubit logical_idx.
pub fn (l &Layout) physical_of(logical_idx int) !int {
	if !l.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'layout is uninitialized')
	}
	if logical_idx < 0 || logical_idx >= l.n_qubits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'logical qubit index out of bounds')
	}
	return l.l2p[logical_idx]
}

// logical_of returns the logical qubit currently placed on physical_idx.
pub fn (l &Layout) logical_of(physical_idx int) !int {
	if !l.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'layout is uninitialized')
	}
	if physical_idx < 0 || physical_idx >= l.n_qubits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'physical qubit index out of bounds')
	}
	return l.p2l[physical_idx]
}

// apply_swap swaps the logical qubits residing on physical qubits p0 and p1 atomically.
pub fn (mut l Layout) apply_swap(p0 int, p1 int) ! {
	if !l.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'layout is uninitialized')
	}
	if p0 < 0 || p0 >= l.n_qubits || p1 < 0 || p1 >= l.n_qubits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'physical qubit index out of bounds')
	}
	if p0 == p1 {
		return errors.new_literal(err_invalid_layout, .invalid_input, 'cannot swap physical qubit with itself')
	}
	l0 := l.p2l[p0]
	l1 := l.p2l[p1]
	l.p2l[p0] = l1
	l.p2l[p1] = l0
	l.l2p[l0] = p1
	l.l2p[l1] = p0
}

// is_bijective checks that l2p and p2l are exact mutual inverses.
pub fn (l &Layout) is_bijective() bool {
	if !l.is_valid() || l.l2p.len != l.n_qubits || l.p2l.len != l.n_qubits {
		return false
	}
	for i in 0 .. l.n_qubits {
		p := l.l2p[i]
		if p < 0 || p >= l.n_qubits || l.p2l[p] != i {
			return false
		}
	}
	return true
}

// validate verifies that l is initialized and bijective.
pub fn (l &Layout) validate() ! {
	if !l.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'layout is uninitialized')
	}
	if !l.is_bijective() {
		return errors.new_literal(err_invalid_layout, .invalid_input, 'layout is not bijective')
	}
}

// clone creates an independent owned copy of l.
pub fn (l &Layout) clone() !Layout {
	l.validate()!
	mut l2p_c := []int{len: l.n_qubits}
	mut p2l_c := []int{len: l.n_qubits}
	unsafe {
		l2p_c.flags.set(.noslices)
		p2l_c.flags.set(.noslices)
	}
	for i in 0 .. l.n_qubits {
		l2p_c[i] = l.l2p[i]
		p2l_c[i] = l.p2l[i]
	}
	return Layout{
		n_qubits:    l.n_qubits
		initialized: true
		l2p:         l2p_c
		p2l:         p2l_c
	}
}

// destroy releases owned mapping slices idempotently under -gc none.
pub fn (mut l Layout) destroy() {
	unsafe {
		l.l2p.free()
		l.p2l.free()
	}
	l = Layout{}
}

// CostModel defines explicit positive weights for circuit compilation cost estimation.
// Zero value fails validate() closed.
pub struct CostModel {
pub:
	single_qubit_cost f64
	two_qubit_cost    f64
	swap_cost         f64
	depth_weight      f64
}

// validate ensures all weights are finite, non-negative, and at least one gate weight is positive.
pub fn (m CostModel) validate() ! {
	if !math.is_finite(m.single_qubit_cost) || !math.is_finite(m.two_qubit_cost)
		|| !math.is_finite(m.swap_cost) || !math.is_finite(m.depth_weight) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cost model weights must be finite')
	}
	if m.single_qubit_cost < 0.0 || m.two_qubit_cost < 0.0 || m.swap_cost < 0.0
		|| m.depth_weight < 0.0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cost model weights must be non-negative')
	}
	if m.single_qubit_cost == 0.0 && m.two_qubit_cost == 0.0 && m.swap_cost == 0.0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cost model requires at least one positive gate weight')
	}
}

// CostReport summarizes depth, gate counts (including 3-qubit pre-lowering gates), and weighted cost.
// Pure value type with zero heap allocations.
pub struct CostReport {
pub:
	depth              int
	single_qubit_gates int
	two_qubit_gates    int
	multi_qubit_gates  int
	swap_count         int
	total_cost         f64
}

// evaluate computes CostReport for circuit c under CostModel m.
pub fn (m CostModel) evaluate(c &quantum.Circuit) !CostReport {
	m.validate()!
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	c.validate()!
	depth := c.depth()!
	mut single := 0
	mut two := 0
	mut multi := 0
	mut swaps := 0
	n_ops := c.op_count()
	for i in 0 .. n_ops {
		op := c.op_at(i)!
		if !op.kind.is_unitary() {
			continue
		}
		arity := op.kind.arity()
		if arity == 1 {
			single++
		} else if arity == 2 {
			if op.kind == .swap {
				swaps++
			} else {
				two++
			}
		} else if arity == 3 {
			multi++
		}
	}
	mut total := 0.0
	if single > 0 {
		total += f64(single) * m.single_qubit_cost
	}
	if two > 0 {
		total += f64(two) * m.two_qubit_cost
	}
	if multi > 0 {
		total += f64(multi) * (2.0 * m.two_qubit_cost)
	}
	if swaps > 0 {
		total += f64(swaps) * m.swap_cost
	}
	if depth > 0 {
		total += f64(depth) * m.depth_weight
	}
	if !math.is_finite(total) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cost model total_cost is non-finite')
	}
	return CostReport{
		depth:              depth
		single_qubit_gates: single
		two_qubit_gates:    two
		multi_qubit_gates:  multi
		swap_count:         swaps
		total_cost:         total
	}
}

fn (m CostModel) evaluate_ops(ops []quantum.Operation, num_qubits int) !CostReport {
	mut q_depth := []int{len: num_qubits}
	unsafe {
		q_depth.flags.set(.noslices)
	}
	defer {
		unsafe { q_depth.free() }
	}
	mut depth := 0
	mut single := 0
	mut two := 0
	mut multi := 0
	mut swaps := 0
	for op in ops {
		if op.kind == .barrier {
			continue
		}
		arity := op.kind.arity()
		mut d := 0
		if arity >= 1 && op.q0 >= 0 && op.q0 < num_qubits {
			if q_depth[op.q0] > d {
				d = q_depth[op.q0]
			}
		}
		if arity >= 2 && op.q1 >= 0 && op.q1 < num_qubits {
			if q_depth[op.q1] > d {
				d = q_depth[op.q1]
			}
		}
		if arity == 3 && op.q2 >= 0 && op.q2 < num_qubits {
			if q_depth[op.q2] > d {
				d = q_depth[op.q2]
			}
		}
		next_d := d + 1
		if arity >= 1 && op.q0 >= 0 && op.q0 < num_qubits {
			q_depth[op.q0] = next_d
		}
		if arity >= 2 && op.q1 >= 0 && op.q1 < num_qubits {
			q_depth[op.q1] = next_d
		}
		if arity == 3 && op.q2 >= 0 && op.q2 < num_qubits {
			q_depth[op.q2] = next_d
		}
		if next_d > depth {
			depth = next_d
		}
		if !op.kind.is_unitary() {
			continue
		}
		if arity == 1 {
			single++
		} else if arity == 2 {
			if op.kind == .swap {
				swaps++
			} else {
				two++
			}
		} else if arity == 3 {
			multi++
		}
	}
	mut total := 0.0
	if single > 0 {
		total += f64(single) * m.single_qubit_cost
	}
	if two > 0 {
		total += f64(two) * m.two_qubit_cost
	}
	if multi > 0 {
		total += f64(multi) * (2.0 * m.two_qubit_cost)
	}
	if swaps > 0 {
		total += f64(swaps) * m.swap_cost
	}
	if depth > 0 {
		total += f64(depth) * m.depth_weight
	}
	if !math.is_finite(total) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cost model total_cost is non-finite')
	}
	return CostReport{
		depth:              depth
		single_qubit_gates: single
		two_qubit_gates:    two
		multi_qubit_gates:  multi
		swap_count:         swaps
		total_cost:         total
	}
}

// CompileConfig specifies target basis, cost model, ordered pass pipeline, and op ceiling.
// Zero value fails validate() closed.
pub struct CompileConfig {
pub:
	basis            BasisGateSet
	cost_model       CostModel
	passes           []PassKind
	max_compiled_ops int
}

// validate checks basis, cost_model, non-empty passes (none .unset), and positive max_compiled_ops.
pub fn (cfg CompileConfig) validate() ! {
	cfg.basis.validate()!
	cfg.cost_model.validate()!
	if cfg.passes.len == 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'compile passes must not be empty')
	}
	mut route_count := 0
	for p in cfg.passes {
		if p == .unset {
			return errors.new_literal(err_invalid_config, .invalid_input, 'compile pass kind cannot be unset')
		}
		if p == .route_swaps {
			route_count++
		}
	}
	if route_count > 1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'route_swaps pass may appear at most once')
	}
	if cfg.max_compiled_ops <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_compiled_ops must be positive')
	}
}

// CompileResult owns the compiled Circuit, initial/final bijective Layouts, and cost metrics.
// Owned children are private to prevent shallow-copy double-free under -gc none;
// access via clone_*() or take_circuit(). Call destroy() idempotently.
pub struct CompileResult {
	initialized bool
mut:
	circ        quantum.Circuit
	init_layout Layout
	fin_layout  Layout
pub:
	before_cost    CostReport
	after_cost     CostReport
	inserted_swaps int
}

// is_valid reports whether r holds an initialized CompileResult with live circuit and both layouts.
pub fn (r &CompileResult) is_valid() bool {
	return r.initialized && r.circ.is_valid() && r.init_layout.is_valid() && r.fin_layout.is_valid()
}

// op_count returns the number of operations in the compiled circuit (0 if invalid/taken).
pub fn (r &CompileResult) op_count() int {
	return if r.initialized && r.circ.is_valid() { r.circ.op_count() } else { 0 }
}

// physical_of_final returns the physical qubit index holding logical_idx after compilation.
pub fn (r &CompileResult) physical_of_final(logical_idx int) !int {
	if !r.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized compile result')
	}
	return r.fin_layout.physical_of(logical_idx)
}

// clone_circuit returns an independent deep copy of the compiled Circuit.
pub fn (r &CompileResult) clone_circuit() !quantum.Circuit {
	if !r.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized compile result')
	}
	return r.circ.clone()
}

// take_circuit transfers ownership of the compiled Circuit out of r, invalidating r's circuit slot.
pub fn (mut r CompileResult) take_circuit() !quantum.Circuit {
	if !r.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized compile result')
	}
	out := r.circ
	r.circ = quantum.Circuit{}
	return out
}

// clone_initial_layout returns an independent deep copy of the initial Layout.
pub fn (r &CompileResult) clone_initial_layout() !Layout {
	if !r.init_layout.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized compile result')
	}
	return r.init_layout.clone()
}

// clone_final_layout returns an independent deep copy of the final Layout.
pub fn (r &CompileResult) clone_final_layout() !Layout {
	if !r.fin_layout.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized compile result')
	}
	return r.fin_layout.clone()
}

// destroy releases compiled circuit and layout storage idempotently under -gc none.
pub fn (mut r CompileResult) destroy() {
	r.circ.destroy()
	r.init_layout.destroy()
	r.fin_layout.destroy()
	r = CompileResult{}
}

fn append_compile_op(mut ops []quantum.Operation, op quantum.Operation, max_ops int) ! {
	if ops.len >= max_ops {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'compiled operation count exceeded max_compiled_ops')
	}
	if ops.len < ops.cap {
		ops << op
		return
	}
	mut new_cap := if ops.cap == 0 { 16 } else { ops.cap * 2 }
	if new_cap > max_ops || new_cap < ops.cap {
		new_cap = max_ops
	}
	mut next_ops := []quantum.Operation{cap: new_cap}
	unsafe {
		next_ops.flags.set(.noslices)
	}
	for i in 0 .. ops.len {
		next_ops << ops[i]
	}
	next_ops << op
	unsafe {
		ops.free()
		ops = next_ops
	}
}

fn are_inverse_ops(a quantum.Operation, b quantum.Operation) bool {
	if a.kind == .unset || b.kind == .unset {
		return false
	}
	arity_a := a.kind.arity()
	arity_b := b.kind.arity()
	if arity_a != arity_b {
		return false
	}
	if arity_a == 1 {
		if a.q0 != b.q0 {
			return false
		}
		return match a.kind {
			.id, .x, .y, .z, .h { b.kind == a.kind }
			.s { b.kind == .sdg }
			.sdg { b.kind == .s }
			.t { b.kind == .tdg }
			.tdg { b.kind == .t }
			else { false }
		}
	}
	if arity_a == 2 {
		if a.q0 != b.q0 || a.q1 != b.q1 {
			return false
		}
		return match a.kind {
			.cx, .cy, .cz, .swap { b.kind == a.kind }
			else { false }
		}
	}
	return false
}

struct KeptOpNode {
	op      quantum.Operation
	prev_q0 int
	prev_q1 int
	prev_q2 int
mut:
	active bool
}

fn run_cancel_inverses(ops []quantum.Operation, num_qubits int) ![]quantum.Operation {
	mut last_on_q := []int{len: num_qubits, init: -1}
	mut nodes := []KeptOpNode{cap: if ops.len > 0 { ops.len } else { 1 }}
	unsafe {
		last_on_q.flags.set(.noslices)
		nodes.flags.set(.noslices)
	}
	defer {
		unsafe {
			last_on_q.free()
			nodes.free()
		}
	}
	for op in ops {
		arity := op.kind.arity()
		if !op.kind.is_unitary() {
			p0 := last_on_q[op.q0]
			idx := nodes.len
			nodes << KeptOpNode{
				op:      op
				prev_q0: p0
				prev_q1: -1
				prev_q2: -1
				active:  true
			}
			last_on_q[op.q0] = idx
			continue
		}
		if arity == 1 {
			p0 := last_on_q[op.q0]
			if p0 >= 0 && nodes[p0].active && are_inverse_ops(nodes[p0].op, op) {
				nodes[p0].active = false
				last_on_q[op.q0] = nodes[p0].prev_q0
				continue
			}
			idx := nodes.len
			nodes << KeptOpNode{
				op:      op
				prev_q0: p0
				prev_q1: -1
				prev_q2: -1
				active:  true
			}
			last_on_q[op.q0] = idx
		} else if arity == 2 {
			p0 := last_on_q[op.q0]
			p1 := last_on_q[op.q1]
			if p0 >= 0 && p0 == p1 && nodes[p0].active && are_inverse_ops(nodes[p0].op, op) {
				nodes[p0].active = false
				last_on_q[op.q0] = nodes[p0].prev_q0
				last_on_q[op.q1] = nodes[p0].prev_q1
				continue
			}
			idx := nodes.len
			nodes << KeptOpNode{
				op:      op
				prev_q0: p0
				prev_q1: p1
				prev_q2: -1
				active:  true
			}
			last_on_q[op.q0] = idx
			last_on_q[op.q1] = idx
		} else {
			p0 := last_on_q[op.q0]
			p1 := last_on_q[op.q1]
			p2 := last_on_q[op.q2]
			idx := nodes.len
			nodes << KeptOpNode{
				op:      op
				prev_q0: p0
				prev_q1: p1
				prev_q2: p2
				active:  true
			}
			last_on_q[op.q0] = idx
			last_on_q[op.q1] = idx
			last_on_q[op.q2] = idx
		}
	}
	mut active_count := 0
	for i in 0 .. nodes.len {
		if nodes[i].active {
			active_count++
		}
	}
	mut out := []quantum.Operation{cap: if active_count > 0 { active_count } else { 1 }}
	unsafe {
		out.flags.set(.noslices)
	}
	for i in 0 .. nodes.len {
		if nodes[i].active {
			out << nodes[i].op
		}
	}
	return out
}

fn is_mergeable_rotation(kind quantum.GateKind) bool {
	return kind == .rx || kind == .ry || kind == .rz || kind == .phase
}

fn is_zero_mod_2pi(angle f64) bool {
	two_pi := 2.0 * math.pi
	mut rem := math.fmod(angle, two_pi)
	if rem < 0.0 {
		rem += two_pi
	}
	return rem < 1e-12 || (two_pi - rem) < 1e-12
}

struct MergeOpNode {
mut:
	op      quantum.Operation
	prev_q0 int
	active  bool
}

fn run_merge_rotations(ops []quantum.Operation, num_qubits int) ![]quantum.Operation {
	mut last_on_q := []int{len: num_qubits, init: -1}
	mut nodes := []MergeOpNode{cap: if ops.len > 0 { ops.len } else { 1 }}
	unsafe {
		last_on_q.flags.set(.noslices)
		nodes.flags.set(.noslices)
	}
	defer {
		unsafe {
			last_on_q.free()
			nodes.free()
		}
	}
	for op in ops {
		arity := op.kind.arity()
		if !op.kind.is_unitary() || arity != 1 || !is_mergeable_rotation(op.kind) {
			idx := nodes.len
			nodes << MergeOpNode{
				op:      op
				prev_q0: last_on_q[op.q0]
				active:  true
			}
			last_on_q[op.q0] = idx
			if arity >= 2 {
				last_on_q[op.q1] = idx
			}
			if arity >= 3 {
				last_on_q[op.q2] = idx
			}
			continue
		}
		p0 := last_on_q[op.q0]
		if p0 >= 0 && nodes[p0].active && nodes[p0].op.kind == op.kind
			&& nodes[p0].op.q0 == op.q0 {
			a_ang := if nodes[p0].op.kind == .phase {
				nodes[p0].op.lam
			} else {
				nodes[p0].op.theta
			}
			b_ang := if op.kind == .phase { op.lam } else { op.theta }
			combined := a_ang + b_ang
			if math.abs(a_ang) <= 1e6 && math.abs(b_ang) <= 1e6 && math.is_finite(combined) {
				if is_zero_mod_2pi(combined) {
					nodes[p0].active = false
					last_on_q[op.q0] = nodes[p0].prev_q0
				} else if op.kind == .phase {
					nodes[p0].op = quantum.Operation{
						kind: .phase
						q0:   op.q0
						lam:  combined
					}
				} else {
					nodes[p0].op = quantum.Operation{
						kind:  op.kind
						q0:    op.q0
						theta: combined
					}
				}
				continue
			}
		}
		ang := if op.kind == .phase { op.lam } else { op.theta }
		if math.abs(ang) <= 1e6 && is_zero_mod_2pi(ang) {
			continue
		}
		idx := nodes.len
		nodes << MergeOpNode{
			op:      op
			prev_q0: p0
			active:  true
		}
		last_on_q[op.q0] = idx
	}
	mut active_count := 0
	for i in 0 .. nodes.len {
		if nodes[i].active {
			active_count++
		}
	}
	mut out := []quantum.Operation{cap: if active_count > 0 { active_count } else { 1 }}
	unsafe {
		out.flags.set(.noslices)
	}
	for i in 0 .. nodes.len {
		if nodes[i].active {
			out << nodes[i].op
		}
	}
	return out
}

const max_exact_pi_shift_angle = 1e3

fn can_lower_s(b BasisGateSet) bool {
	return b.allow_s || b.allow_rz || b.allow_phase || b.allow_t || b.allow_u3
}

fn can_lower_sdg(b BasisGateSet) bool {
	return b.allow_sdg || b.allow_rz || b.allow_phase || b.allow_tdg || b.allow_u3
}

fn append_rz_plus_pi(mut out []quantum.Operation, q0 int, angle f64, max_ops int) ! {
	if math.abs(angle) <= max_exact_pi_shift_angle {
		append_compile_op(mut out, quantum.Operation{
			kind:  .rz
			q0:    q0
			theta: angle + math.pi
		}, max_ops)!
		return
	}
	append_compile_op(mut out, quantum.Operation{
		kind:  .rz
		q0:    q0
		theta: angle
	}, max_ops)!
	append_compile_op(mut out, quantum.Operation{
		kind:  .rz
		q0:    q0
		theta: math.pi
	}, max_ops)!
}

fn emit_lowered_op(op quantum.Operation, basis BasisGateSet, mut out []quantum.Operation, max_ops int, depth int) ! {
	if depth > 6 {
		return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'gate lowering recursion limit exceeded')
	}
	if !op.kind.is_unitary() || basis.supports(op.kind) {
		append_compile_op(mut out, op, max_ops)!
		return
	}
	match op.kind {
		.id {
			return
		}
		.swap {
			if !basis.allow_cx {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower swap without cx in basis')
			}
			append_compile_op(mut out, quantum.Operation{
				kind: .cx
				q0:   op.q0
				q1:   op.q1
			}, max_ops)!
			append_compile_op(mut out, quantum.Operation{
				kind: .cx
				q0:   op.q1
				q1:   op.q0
			}, max_ops)!
			append_compile_op(mut out, quantum.Operation{
				kind: .cx
				q0:   op.q0
				q1:   op.q1
			}, max_ops)!
		}
		.cz {
			if !basis.allow_cx {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower cz without cx in basis')
			}
			emit_lowered_op(quantum.Operation{
				kind: .h
				q0:   op.q1
			}, basis, mut out, max_ops, depth + 1)!
			append_compile_op(mut out, quantum.Operation{
				kind: .cx
				q0:   op.q0
				q1:   op.q1
			}, max_ops)!
			emit_lowered_op(quantum.Operation{
				kind: .h
				q0:   op.q1
			}, basis, mut out, max_ops, depth + 1)!
		}
		.cy {
			if !basis.allow_cx {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower cy without cx in basis')
			}
			emit_lowered_op(quantum.Operation{
				kind: .sdg
				q0:   op.q1
			}, basis, mut out, max_ops, depth + 1)!
			append_compile_op(mut out, quantum.Operation{
				kind: .cx
				q0:   op.q0
				q1:   op.q1
			}, max_ops)!
			emit_lowered_op(quantum.Operation{
				kind: .s
				q0:   op.q1
			}, basis, mut out, max_ops, depth + 1)!
		}
		.ccx {
			if !basis.allow_cx {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower ccx without cx in basis')
			}
			c0 := op.q0
			c1 := op.q1
			t := op.q2
			emit_lowered_op(quantum.Operation{ kind: .h, q0: t }, basis, mut out, max_ops,
				depth + 1)!
			append_compile_op(mut out, quantum.Operation{ kind: .cx, q0: c1, q1: t }, max_ops)!
			emit_lowered_op(quantum.Operation{ kind: .tdg, q0: t }, basis, mut out, max_ops,
				depth + 1)!
			append_compile_op(mut out, quantum.Operation{ kind: .cx, q0: c0, q1: t }, max_ops)!
			emit_lowered_op(quantum.Operation{ kind: .t, q0: t }, basis, mut out, max_ops,
				depth + 1)!
			append_compile_op(mut out, quantum.Operation{ kind: .cx, q0: c1, q1: t }, max_ops)!
			emit_lowered_op(quantum.Operation{ kind: .tdg, q0: t }, basis, mut out, max_ops,
				depth + 1)!
			append_compile_op(mut out, quantum.Operation{ kind: .cx, q0: c0, q1: t }, max_ops)!
			emit_lowered_op(quantum.Operation{ kind: .t, q0: c1 }, basis, mut out, max_ops,
				depth + 1)!
			emit_lowered_op(quantum.Operation{ kind: .t, q0: t }, basis, mut out, max_ops,
				depth + 1)!
			append_compile_op(mut out, quantum.Operation{ kind: .cx, q0: c0, q1: c1 }, max_ops)!
			emit_lowered_op(quantum.Operation{ kind: .h, q0: t }, basis, mut out, max_ops,
				depth + 1)!
			emit_lowered_op(quantum.Operation{ kind: .t, q0: c0 }, basis, mut out, max_ops,
				depth + 1)!
			emit_lowered_op(quantum.Operation{ kind: .tdg, q0: c1 }, basis, mut out, max_ops,
				depth + 1)!
			append_compile_op(mut out, quantum.Operation{ kind: .cx, q0: c0, q1: c1 }, max_ops)!
		}
		.h {
			if basis.allow_rz && basis.allow_sx {
				half_pi := math.pi * 0.5
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: half_pi
				}, max_ops)!
				append_compile_op(mut out, quantum.Operation{
					kind: .sx
					q0:   op.q0
				}, max_ops)!
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: half_pi
				}, max_ops)!
			} else if basis.allow_ry && basis.allow_rz {
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: math.pi
				}, max_ops)!
				append_compile_op(mut out, quantum.Operation{
					kind:  .ry
					q0:    op.q0
					theta: math.pi * 0.5
				}, max_ops)!
			} else if basis.allow_u3 {
				append_compile_op(mut out, quantum.Operation{
					kind:  .u3
					q0:    op.q0
					theta: math.pi * 0.5
					phi:   0.0
					lam:   math.pi
				}, max_ops)!
			} else {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower h gate into target basis')
			}
		}
		.s {
			if basis.allow_rz {
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: math.pi * 0.5
				}, max_ops)!
			} else if basis.allow_phase {
				append_compile_op(mut out, quantum.Operation{
					kind: .phase
					q0:   op.q0
					lam:  math.pi * 0.5
				}, max_ops)!
			} else if basis.allow_t {
				append_compile_op(mut out, quantum.Operation{ kind: .t, q0: op.q0 }, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .t, q0: op.q0 }, max_ops)!
			} else if basis.allow_u3 {
				append_compile_op(mut out, quantum.Operation{
					kind: .u3
					q0:   op.q0
					lam:  math.pi * 0.5
				}, max_ops)!
			} else {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower s gate into target basis')
			}
		}
		.sdg {
			if basis.allow_rz {
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: -math.pi * 0.5
				}, max_ops)!
			} else if basis.allow_phase {
				append_compile_op(mut out, quantum.Operation{
					kind: .phase
					q0:   op.q0
					lam:  -math.pi * 0.5
				}, max_ops)!
			} else if basis.allow_tdg {
				append_compile_op(mut out, quantum.Operation{ kind: .tdg, q0: op.q0 }, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .tdg, q0: op.q0 }, max_ops)!
			} else if basis.allow_u3 {
				append_compile_op(mut out, quantum.Operation{
					kind: .u3
					q0:   op.q0
					lam:  -math.pi * 0.5
				}, max_ops)!
			} else {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower sdg gate into target basis')
			}
		}
		.t {
			if basis.allow_rz {
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: math.pi * 0.25
				}, max_ops)!
			} else if basis.allow_phase {
				append_compile_op(mut out, quantum.Operation{
					kind: .phase
					q0:   op.q0
					lam:  math.pi * 0.25
				}, max_ops)!
			} else if basis.allow_u3 {
				append_compile_op(mut out, quantum.Operation{
					kind: .u3
					q0:   op.q0
					lam:  math.pi * 0.25
				}, max_ops)!
			} else {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower t gate into target basis')
			}
		}
		.tdg {
			if basis.allow_rz {
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: -math.pi * 0.25
				}, max_ops)!
			} else if basis.allow_phase {
				append_compile_op(mut out, quantum.Operation{
					kind: .phase
					q0:   op.q0
					lam:  -math.pi * 0.25
				}, max_ops)!
			} else if basis.allow_u3 {
				append_compile_op(mut out, quantum.Operation{
					kind: .u3
					q0:   op.q0
					lam:  -math.pi * 0.25
				}, max_ops)!
			} else {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower tdg gate into target basis')
			}
		}
		.z {
			if basis.allow_rz {
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: math.pi
				}, max_ops)!
			} else if basis.allow_phase {
				append_compile_op(mut out, quantum.Operation{
					kind: .phase
					q0:   op.q0
					lam:  math.pi
				}, max_ops)!
			} else if basis.allow_s {
				append_compile_op(mut out, quantum.Operation{ kind: .s, q0: op.q0 }, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .s, q0: op.q0 }, max_ops)!
			} else if basis.allow_h && basis.allow_x {
				append_compile_op(mut out, quantum.Operation{ kind: .h, q0: op.q0 }, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .x, q0: op.q0 }, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .h, q0: op.q0 }, max_ops)!
			} else if basis.allow_u3 {
				append_compile_op(mut out, quantum.Operation{
					kind: .u3
					q0:   op.q0
					lam:  math.pi
				}, max_ops)!
			} else {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower z gate into target basis')
			}
		}
		.x {
			if basis.allow_sx {
				append_compile_op(mut out, quantum.Operation{ kind: .sx, q0: op.q0 }, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .sx, q0: op.q0 }, max_ops)!
			} else if basis.allow_h && basis.allow_z {
				append_compile_op(mut out, quantum.Operation{ kind: .h, q0: op.q0 }, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .z, q0: op.q0 }, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .h, q0: op.q0 }, max_ops)!
			} else if basis.allow_rx {
				append_compile_op(mut out, quantum.Operation{
					kind:  .rx
					q0:    op.q0
					theta: math.pi
				}, max_ops)!
			} else if basis.allow_u3 {
				append_compile_op(mut out, quantum.Operation{
					kind:  .u3
					q0:    op.q0
					theta: math.pi
					lam:   math.pi
				}, max_ops)!
			} else {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower x gate into target basis')
			}
		}
		.y {
			if basis.allow_ry {
				append_compile_op(mut out, quantum.Operation{
					kind:  .ry
					q0:    op.q0
					theta: math.pi
				}, max_ops)!
			} else if basis.allow_u3 {
				append_compile_op(mut out, quantum.Operation{
					kind:  .u3
					q0:    op.q0
					theta: math.pi
					phi:   math.pi * 0.5
					lam:   math.pi * 0.5
				}, max_ops)!
			} else if basis.allow_x && basis.allow_z {
				append_compile_op(mut out, quantum.Operation{ kind: .x, q0: op.q0 }, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .z, q0: op.q0 }, max_ops)!
			} else if basis.allow_x && can_lower_s(basis) && can_lower_sdg(basis) {
				emit_lowered_op(quantum.Operation{ kind: .sdg, q0: op.q0 }, basis, mut out,
					max_ops, depth + 1)!
				append_compile_op(mut out, quantum.Operation{ kind: .x, q0: op.q0 }, max_ops)!
				emit_lowered_op(quantum.Operation{ kind: .s, q0: op.q0 }, basis, mut out,
					max_ops, depth + 1)!
			} else {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower y gate into target basis')
			}
		}
		.sx {
			if basis.allow_rx {
				append_compile_op(mut out, quantum.Operation{
					kind:  .rx
					q0:    op.q0
					theta: math.pi * 0.5
				}, max_ops)!
			} else if basis.allow_h && (basis.allow_s || basis.allow_rz) {
				append_compile_op(mut out, quantum.Operation{ kind: .h, q0: op.q0 }, max_ops)!
				emit_lowered_op(quantum.Operation{ kind: .s, q0: op.q0 }, basis, mut out,
					max_ops, depth + 1)!
				append_compile_op(mut out, quantum.Operation{ kind: .h, q0: op.q0 }, max_ops)!
			} else if basis.allow_u3 {
				append_compile_op(mut out, quantum.Operation{
					kind:  .u3
					q0:    op.q0
					theta: math.pi * 0.5
					phi:   -math.pi * 0.5
					lam:   math.pi * 0.5
				}, max_ops)!
			} else {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower sx gate into target basis')
			}
		}
		.phase {
			if basis.allow_rz {
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: op.lam
				}, max_ops)!
			} else if basis.allow_u3 {
				append_compile_op(mut out, quantum.Operation{
					kind: .u3
					q0:   op.q0
					lam:  op.lam
				}, max_ops)!
			} else {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower phase gate into target basis')
			}
		}
		.rz {
			if basis.allow_phase {
				append_compile_op(mut out, quantum.Operation{
					kind: .phase
					q0:   op.q0
					lam:  op.theta
				}, max_ops)!
			} else if basis.allow_u3 {
				append_compile_op(mut out, quantum.Operation{
					kind: .u3
					q0:   op.q0
					lam:  op.theta
				}, max_ops)!
			} else {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower rz gate into target basis')
			}
		}
		.rx {
			if basis.allow_rz && basis.allow_sx {
				half_pi := math.pi * 0.5
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: half_pi
				}, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .sx, q0: op.q0 }, max_ops)!
				append_rz_plus_pi(mut out, op.q0, op.theta, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .sx, q0: op.q0 }, max_ops)!
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: half_pi
				}, max_ops)!
			} else if basis.allow_h && basis.allow_rz {
				append_compile_op(mut out, quantum.Operation{ kind: .h, q0: op.q0 }, max_ops)!
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: op.theta
				}, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .h, q0: op.q0 }, max_ops)!
			} else if basis.allow_u3 {
				append_compile_op(mut out, quantum.Operation{
					kind:  .u3
					q0:    op.q0
					theta: op.theta
					phi:   -math.pi * 0.5
					lam:   math.pi * 0.5
				}, max_ops)!
			} else {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower rx gate into target basis')
			}
		}
		.ry {
			if basis.allow_rz && basis.allow_sx {
				append_compile_op(mut out, quantum.Operation{ kind: .sx, q0: op.q0 }, max_ops)!
				append_rz_plus_pi(mut out, op.q0, op.theta, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .sx, q0: op.q0 }, max_ops)!
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: math.pi
				}, max_ops)!
			} else if basis.allow_rx && basis.allow_rz {
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: -math.pi * 0.5
				}, max_ops)!
				append_compile_op(mut out, quantum.Operation{
					kind:  .rx
					q0:    op.q0
					theta: op.theta
				}, max_ops)!
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: math.pi * 0.5
				}, max_ops)!
			} else if basis.allow_u3 {
				append_compile_op(mut out, quantum.Operation{
					kind:  .u3
					q0:    op.q0
					theta: op.theta
				}, max_ops)!
			} else {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower ry gate into target basis')
			}
		}
		.u3 {
			if basis.allow_rz && basis.allow_ry {
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: op.lam
				}, max_ops)!
				append_compile_op(mut out, quantum.Operation{
					kind:  .ry
					q0:    op.q0
					theta: op.theta
				}, max_ops)!
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: op.phi
				}, max_ops)!
			} else if basis.allow_rz && basis.allow_sx {
				append_compile_op(mut out, quantum.Operation{
					kind:  .rz
					q0:    op.q0
					theta: op.lam
				}, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .sx, q0: op.q0 }, max_ops)!
				append_rz_plus_pi(mut out, op.q0, op.theta, max_ops)!
				append_compile_op(mut out, quantum.Operation{ kind: .sx, q0: op.q0 }, max_ops)!
				append_rz_plus_pi(mut out, op.q0, op.phi, max_ops)!
			} else {
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot lower u3 gate into target basis')
			}
		}
		else {
			return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'unsupported gate lowering')
		}
	}
}

fn run_decompose_to_basis(ops []quantum.Operation, basis BasisGateSet, max_ops int) ![]quantum.Operation {
	init_cap := if ops.len > 0 { ops.len } else { 1 }
	mut out := []quantum.Operation{cap: init_cap}
	unsafe {
		out.flags.set(.noslices)
	}
	mut ok := false
	defer {
		if !ok {
			unsafe { out.free() }
		}
	}
	for op in ops {
		emit_lowered_op(op, basis, mut out, max_ops, 0)!
	}
	ok = true
	return out
}

fn can_swap_edge(t &Topology, a int, b int, basis BasisGateSet) bool {
	if a == b {
		return false
	}
	ab := t.adj[a * t.n_qubits + b] != 0
	if t.cpl_mode == .undirected {
		return ab
	}
	ba := t.adj[b * t.n_qubits + a] != 0
	if ab && ba {
		return true
	}
	return (ab || ba) && !basis.allow_swap && basis.allow_cx && basis.allow_h
}

fn is_2q_usable(t &Topology, kind quantum.GateKind, p0 int, p1 int, basis BasisGateSet) bool {
	if p0 == p1 {
		return false
	}
	if kind == .swap {
		return can_swap_edge(t, p0, p1, basis)
	}
	fwd := t.adj[p0 * t.n_qubits + p1] != 0
	if t.cpl_mode == .undirected {
		return fwd
	}
	if fwd {
		return true
	}
	rev := t.adj[p1 * t.n_qubits + p0] != 0
	if !rev {
		return false
	}
	if kind == .cx {
		return basis.allow_h && basis.allow_cx
	}
	if kind == .cz {
		return true
	}
	return false
}

fn emit_directed_cx(t &Topology, a int, b int, basis BasisGateSet, mut out []quantum.Operation, max_ops int) ! {
	if t.cpl_mode == .undirected || t.adj[a * t.n_qubits + b] != 0 {
		append_compile_op(mut out, quantum.Operation{ kind: .cx, q0: a, q1: b }, max_ops)!
		return
	}
	if t.adj[b * t.n_qubits + a] != 0 && basis.allow_h && basis.allow_cx {
		append_compile_op(mut out, quantum.Operation{ kind: .h, q0: a }, max_ops)!
		append_compile_op(mut out, quantum.Operation{ kind: .h, q0: b }, max_ops)!
		append_compile_op(mut out, quantum.Operation{ kind: .cx, q0: b, q1: a }, max_ops)!
		append_compile_op(mut out, quantum.Operation{ kind: .h, q0: a }, max_ops)!
		append_compile_op(mut out, quantum.Operation{ kind: .h, q0: b }, max_ops)!
		return
	}
	return errors.new_literal(err_disconnected_topology, .conflict, 'directed edge not available for cx')
}

fn emit_routed_swap(t &Topology, a int, b int, basis BasisGateSet, mut out []quantum.Operation, max_ops int) ! {
	fwd := t.adj[a * t.n_qubits + b] != 0
	rev := t.adj[b * t.n_qubits + a] != 0
	if basis.allow_swap && (t.cpl_mode == .undirected || (fwd && rev)) {
		append_compile_op(mut out, quantum.Operation{ kind: .swap, q0: a, q1: b }, max_ops)!
		return
	}
	if !basis.allow_cx {
		return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'cannot emit swap without swap or cx in basis')
	}
	emit_directed_cx(t, a, b, basis, mut out, max_ops)!
	emit_directed_cx(t, b, a, basis, mut out, max_ops)!
	emit_directed_cx(t, a, b, basis, mut out, max_ops)!
}

fn run_route_swaps(ops []quantum.Operation, t &Topology, mut layout Layout, basis BasisGateSet, max_ops int) !([]quantum.Operation, int) {
	n := layout.num_qubits()
	mut out := []quantum.Operation{cap: if ops.len > 0 { ops.len } else { 1 }}
	mut parent := []int{len: n, init: -1}
	mut queue := []int{len: n}
	mut rev_path := []int{len: n}
	unsafe {
		out.flags.set(.noslices)
		parent.flags.set(.noslices)
		queue.flags.set(.noslices)
		rev_path.flags.set(.noslices)
	}
	mut ok := false
	defer {
		unsafe {
			parent.free()
			queue.free()
			rev_path.free()
			if !ok {
				out.free()
			}
		}
	}
	mut inserted_swaps := 0
	for op in ops {
		arity := op.kind.arity()
		if arity == 1 {
			p0 := layout.physical_of(op.q0)!
			append_compile_op(mut out, quantum.Operation{
				kind:  op.kind
				q0:    p0
				cbit:  op.cbit
				basis: op.basis
				theta: op.theta
				phi:   op.phi
				lam:   op.lam
			}, max_ops)!
			continue
		}
		if arity == 2 {
			mut p0 := layout.physical_of(op.q0)!
			p1 := layout.physical_of(op.q1)!
			if !is_2q_usable(t, op.kind, p0, p1, basis) {
				for i in 0 .. n {
					parent[i] = -1
				}
				mut head := 0
				mut tail := 0
				parent[p0] = p0
				queue[tail] = p0
				tail++
				mut target_v := -1
				for head < tail {
					cur := queue[head]
					head++
					if cur != p1 && is_2q_usable(t, op.kind, cur, p1, basis) {
						target_v = cur
						break
					}
					for nxt in 0 .. n {
						if nxt != p1 && parent[nxt] == -1 && can_swap_edge(t, cur, nxt, basis) {
							parent[nxt] = cur
							queue[tail] = nxt
							tail++
						}
					}
				}
				if target_v == -1 {
					return errors.new_literal(err_disconnected_topology, .conflict, 'no routing path between qubits on topology')
				}
				mut plen := 0
				mut cur := target_v
				for cur != p0 {
					rev_path[plen] = cur
					plen++
					cur = parent[cur]
				}
				rev_path[plen] = p0
				plen++
				for idx := plen - 1; idx > 0; idx-- {
					a := rev_path[idx]
					b := rev_path[idx - 1]
					emit_routed_swap(t, a, b, basis, mut out, max_ops)!
					layout.apply_swap(a, b)!
					inserted_swaps++
				}
				p0 = target_v
			}
			if op.kind == .swap {
				emit_routed_swap(t, p0, p1, basis, mut out, max_ops)!
			} else if t.cpl_mode == .undirected || t.adj[p0 * t.n_qubits + p1] != 0 {
				append_compile_op(mut out, quantum.Operation{
					kind: op.kind
					q0:   p0
					q1:   p1
				}, max_ops)!
			} else if op.kind == .cx {
				emit_directed_cx(t, p0, p1, basis, mut out, max_ops)!
			} else if op.kind == .cz {
				append_compile_op(mut out, quantum.Operation{
					kind: .cz
					q0:   p1
					q1:   p0
				}, max_ops)!
			} else {
				return errors.new_literal(err_disconnected_topology, .conflict, 'directed edge not available for 2-qubit gate')
			}
			continue
		}
		return errors.new_literal(err_unsupported_gate_lowering, .unsupported, '3-qubit gate must be decomposed before routing')
	}
	ok = true
	return out, inserted_swaps
}

fn compile_circuit_pipeline(c &quantum.Circuit, topology &Topology, mut cur_layout Layout, cfg CompileConfig, mut ops []quantum.Operation) !(int, int, int) {
	mut ran_decompose := 0
	mut ran_route := 0
	mut inserted_swaps := 0
	for pass in cfg.passes {
		match pass {
			.unset {
				return errors.new_literal(err_invalid_config, .invalid_input, 'compile pass kind cannot be unset')
			}
			.cancel_inverses {
				next_ops := run_cancel_inverses(ops, c.num_qubits())!
				unsafe {
					ops.free()
					ops = next_ops
				}
			}
			.merge_rotations {
				next_ops := run_merge_rotations(ops, c.num_qubits())!
				unsafe {
					ops.free()
					ops = next_ops
				}
			}
			.decompose_to_basis {
				next_ops := run_decompose_to_basis(ops, cfg.basis, cfg.max_compiled_ops)!
				unsafe {
					ops.free()
					ops = next_ops
				}
				ran_decompose = 1
			}
			.route_swaps {
				next_ops, swaps := run_route_swaps(ops, topology, mut cur_layout, cfg.basis,
					cfg.max_compiled_ops)!
				unsafe {
					ops.free()
					ops = next_ops
				}
				inserted_swaps += swaps
				ran_route = 1
			}
		}
	}
	return ran_decompose, ran_route, inserted_swaps
}

fn remap_ops_by_layout(mut ops []quantum.Operation, lay &Layout) ! {
	for i in 0 .. ops.len {
		op := ops[i]
		ar := op.kind.arity()
		if ar == 1 {
			p0 := lay.physical_of(op.q0)!
			ops[i] = quantum.Operation{
				kind:  op.kind
				q0:    p0
				cbit:  op.cbit
				basis: op.basis
				theta: op.theta
				phi:   op.phi
				lam:   op.lam
			}
		} else if ar == 2 {
			p0 := lay.physical_of(op.q0)!
			p1 := lay.physical_of(op.q1)!
			ops[i] = quantum.Operation{
				kind:  op.kind
				q0:    p0
				q1:    p1
				cbit:  op.cbit
				basis: op.basis
				theta: op.theta
				phi:   op.phi
				lam:   op.lam
			}
		} else if ar == 3 {
			p0 := lay.physical_of(op.q0)!
			p1 := lay.physical_of(op.q1)!
			p2 := lay.physical_of(op.q2)!
			ops[i] = quantum.Operation{
				kind:  op.kind
				q0:    p0
				q1:    p1
				q2:    p2
				cbit:  op.cbit
				basis: op.basis
				theta: op.theta
				phi:   op.phi
				lam:   op.lam
			}
		}
	}
}

// compile_circuit transforms c through cfg.passes against topology and initial_layout,
// returning an equivalent compiled circuit (up to global phase and final_layout).
pub fn compile_circuit(c &quantum.Circuit, topology &Topology, initial_layout &Layout, cfg CompileConfig) !CompileResult {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'input circuit is uninitialized')
	}
	c.validate()!
	topology.validate()!
	initial_layout.validate()!
	cfg.validate()!
	if c.num_qubits() != initial_layout.num_qubits() {
		return errors.new_literal(err_invalid_layout, .invalid_input, 'circuit qubit count does not match initial layout')
	}
	if c.num_qubits() > topology.num_qubits() {
		return errors.new_literal(err_invalid_layout, .invalid_input, 'circuit qubit count exceeds topology size')
	}
	before_cost := cfg.cost_model.evaluate(c)!
	n_ops := c.op_count()
	mut ops := []quantum.Operation{cap: if n_ops > 0 { n_ops } else { 1 }}
	unsafe {
		ops.flags.set(.noslices)
	}
	for i in 0 .. n_ops {
		op := c.op_at(i) or {
			unsafe { ops.free() }
			return err
		}
		ops << op
	}
	mut cur_layout := initial_layout.clone() or {
		unsafe { ops.free() }
		return err
	}
	mut init_layout := initial_layout.clone() or {
		cur_layout.destroy()
		unsafe { ops.free() }
		return err
	}
	ran_decompose, ran_route, inserted_swaps := compile_circuit_pipeline(c, topology, mut
		cur_layout, cfg, mut ops) or {
		cur_layout.destroy()
		init_layout.destroy()
		unsafe { ops.free() }
		return err
	}
	if ops.len > cfg.max_compiled_ops {
		cur_layout.destroy()
		init_layout.destroy()
		unsafe { ops.free() }
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'compiled operation count exceeded max_compiled_ops')
	}
	if ran_decompose != 0 {
		for op in ops {
			if op.kind.is_unitary() && !cfg.basis.supports(op.kind) {
				cur_layout.destroy()
				init_layout.destroy()
				unsafe { ops.free() }
				return errors.new_literal(err_unsupported_gate_lowering, .unsupported, 'compiled op is not in target basis')
			}
		}
	}
	if ran_route == 0 {
		remap_ops_by_layout(mut ops, &cur_layout) or {
			cur_layout.destroy()
			init_layout.destroy()
			unsafe { ops.free() }
			return err
		}
	} else {
		for op in ops {
			if op.kind.arity() == 2 {
				if op.q0 < 0 || op.q0 >= topology.n_qubits || op.q1 < 0
					|| op.q1 >= topology.n_qubits {
					cur_layout.destroy()
					init_layout.destroy()
					unsafe { ops.free() }
					return errors.new_literal(err_out_of_bounds, .invalid_input, 'routed qubit index out of bounds')
				}
				if topology.adj[op.q0 * topology.n_qubits + op.q1] == 0 {
					cur_layout.destroy()
					init_layout.destroy()
					unsafe { ops.free() }
					return errors.new_literal(err_disconnected_topology, .conflict, 'routed 2-qubit op violates topology edge')
				}
			}
		}
	}
	in_lim := c.limits()
	out_qubits := c.num_qubits()
	out_cbits := c.num_cbits()
	out_lim := quantum.CircuitLimits{
		max_qubits:    if in_lim.max_qubits > out_qubits { in_lim.max_qubits } else { out_qubits }
		max_cbits:     if in_lim.max_cbits > out_cbits { in_lim.max_cbits } else { out_cbits }
		max_ops:       cfg.max_compiled_ops
		max_registers: in_lim.max_registers
	}
	after_cost := cfg.cost_model.evaluate_ops(ops, out_qubits) or {
		cur_layout.destroy()
		init_layout.destroy()
		unsafe { ops.free() }
		return err
	}
	mut out_circ := quantum.new_circuit(out_qubits, out_cbits, out_lim) or {
		cur_layout.destroy()
		init_layout.destroy()
		unsafe { ops.free() }
		return err
	}
	for op in ops {
		out_circ.add_op(op) or {
			out_circ.destroy()
			cur_layout.destroy()
			init_layout.destroy()
			unsafe { ops.free() }
			return err
		}
	}
	unsafe {
		ops.free()
	}
	return CompileResult{
		initialized:    true
		circ:           out_circ
		init_layout:    init_layout
		fin_layout:     cur_layout
		before_cost:    before_cost
		after_cost:     after_cost
		inserted_swaps: inserted_swaps
	}
}
