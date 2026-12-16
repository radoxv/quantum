Module {
	name: 'quantum'
	description: 'Explicit-policy quantum circuit IR, OpenQASM/QIR interchange, classical statevector/density-matrix and Clifford stabilizer simulation, compilation, fault-tolerant estimation, noise/QEC decoding, and remote provider adapters for V'
	version: '0.2.0'
	license: 'MIT'
	author: 'Lukasz Radkiewicz'
	repo_url: 'https://github.com/radoxv/quantum'
	repo_branch: 'main'
	dependencies: [
		'https://github.com/radoxv/base',
		'https://github.com/radoxv/memory',
		'https://github.com/radoxv/kernels',
		'https://github.com/radoxv/codec',
		'https://github.com/radoxv/collections',
		'https://github.com/radoxv/tensor',
		'https://github.com/radoxv/linalg',
		'https://github.com/radoxv/observe',
		'https://github.com/radoxv/security',
		'https://github.com/radoxv/wire',
	]
}
