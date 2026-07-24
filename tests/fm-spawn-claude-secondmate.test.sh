#!/usr/bin/env bash
# A secondmate-DOMAIN claude launch must use the claude-secondmate wrapper, while firstmate's
# own claude launches stay on plain claude.
# The domain is either kind=secondmate (the supervisor) or a launch whose FM_HOME carries the
# .fm-secondmate-home marker (a crewmate the secondmate itself spawns, which runs with
# FM_HOME set to the secondmate home).
# launch_template is extracted from fm-spawn.sh and exercised directly because sourcing the
# whole script runs its spawn side effects.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# Extract just the launch_template function so the full spawn script does not execute.
eval "$(sed -n '/^launch_template() {/,/^}/p' "$ROOT/bin/fm-spawn.sh")"

TMP=$(fm_test_tmproot fm-spawn-claude-secondmate)
PRIMARY="$TMP/primary"   # an ordinary firstmate home: no .fm-secondmate-home marker
SECOND="$TMP/second"     # a secondmate home: marker present
mkdir -p "$PRIMARY" "$SECOND"
: > "$SECOND/.fm-secondmate-home"

# 1. Firstmate's own crewmate (kind=ship, home has no marker) launches plain claude, never the wrapper.
out=$(FM_HOME="$PRIMARY" launch_template claude ship)
assert_contains "$out" 'claude --dangerously-skip-permissions' 'primary crewmate launches plain claude'
assert_not_contains "$out" 'claude-secondmate' 'primary crewmate must not launch claude-secondmate'

# 2. The secondmate supervisor (kind=secondmate) launches the wrapper regardless of FM_HOME.
out=$(FM_HOME="$PRIMARY" launch_template claude secondmate)
assert_contains "$out" 'claude-secondmate --dangerously-skip-permissions' 'secondmate supervisor launches claude-secondmate'

# 3. A crewmate the secondmate spawns (kind=ship, FM_HOME is a secondmate home) launches the wrapper.
out=$(FM_HOME="$SECOND" launch_template claude ship)
assert_contains "$out" 'claude-secondmate --dangerously-skip-permissions' 'secondmate-domain crewmate launches claude-secondmate'

pass 'claude-secondmate launch routing: supervisor + domain crewmate use the wrapper, primary unaffected'
