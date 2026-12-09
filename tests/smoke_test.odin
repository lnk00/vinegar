// Proves that `odin test` runs. Phase 2 adds the key-sequence tests, phase 3 the plan tests.
package tests

import "core:testing"

@(test)
harness_runs :: proc(t: ^testing.T) {
	testing.expect_value(t, 1 + 1, 2)
}
