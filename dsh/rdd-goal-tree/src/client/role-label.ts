/**
 * The duty → role label fallback (role-label fallback), extracted as a
 * dependency-free pure function so the smoke suite can assert every state
 * directly (this module must never import react or node builtins — the client
 * bundle wraps it alongside the dock entry, and the host-side compile emits it
 * under lib/client/ for node-side imports).
 *
 * A manually grafted work node can carry `role` without `duty` (the bridge
 * auto-slot stamps duty at graft time, the general graft/claim paths now do the
 * same — but existing runs predate that fill and are never rewritten). The
 * display layer reads duty first and falls back to role, so such a node shows
 * its real role instead of `?` while the stored state stays untouched:
 *   ① duty non-blank  → duty  (the stored duty segment wins, zero display change
 *                               for every bridge node that already has one);
 *   ② duty blank, role non-blank → role (the fallback the whole fix is about);
 *   ③ both blank      → null  (a plain generic work node: the caller keeps its
 *                               own `?` degradation — never a guessed role).
 * The returned text is the SOURCE spelling: case formatting stays with the
 * caller (the strip upper-cases it, the detail identity band lower-cases the
 * fallback so a legacy node and a duty-filled one read the same).
 * @module rdd-goal-tree/client/role-label
 */

/**
 * Resolve a node's displayed role source from its duty and role fields.
 * @param duty - the node's duty segment label (may be absent on old wire/hosts).
 * @param role - the node's declared role (may be absent on old wire/hosts).
 * @returns the duty when non-blank, else the role when non-blank, else null.
 */
export function roleLabelOf(
  duty: string | null | undefined,
  role: string | null | undefined,
): string | null {
  if (typeof duty === 'string' && duty.trim() !== '') return duty
  if (typeof role === 'string' && role.trim() !== '') return role
  return null
}