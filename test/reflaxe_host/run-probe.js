'use strict'

const fs = require('node:fs')
const path = require('node:path')

// Both probes run synchronously. Keep the original assertion failure after cleanup.
const probe = process.argv[2]
if (probe !== 'prepare' && probe !== 'digest') throw new Error('Expected prepare or digest')
const file = path.resolve(`.tmp/reflaxe-host-${probe}.js`)
try {
	require(file)
} finally {
	fs.unlinkSync(file)
}
