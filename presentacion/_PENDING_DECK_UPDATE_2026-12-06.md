# Pending deck update — methodology revision 2026-12-06.3

The decks were **not** rebuilt in this revision (the build is two separate scripts, the
slide count of 36 is deliberate, and a rebuild re-renders every slide). This file lists the
text changes to make in `build_pptx_cursor.py` (Spanish) and `build_pptx_cursor_en.py`
(English) the next time the deck is built. The two builders are independent files (no
translation table): each change below names the Spanish line and its English twin.

What changed and why: [`../docs/ai-agents-code-methodology/METHODOLOGY_REVISION.md`](../docs/ai-agents-code-methodology/METHODOLOGY_REVISION.md).

Keep every string the same length or shorter where noted — the boxes are sized to the
current text. After the rebuild, open both `.pptx` files and check slides 14, 22, 23 and 30
for overflow by eye.

---

## Slide 22 — "El flujo real de 11 etapas" / "The real 11-stage flow"

Step 6 (the test-integrity gate). Same box width; keep under ~62 characters.

| | Current | New |
|---|---|---|
| ES (`slide_22`, `steps`) | `("6", "Implementar: TDD RED → GREEN, mínimo", False),` | `("6", "Implementar: RED congelado → GREEN, mínimo", True),` |
| EN (`slide_22`, `steps`) | `("6", "Implement: TDD RED → GREEN, minimal", False),` | `("6", "Implement: RED frozen → GREEN, minimal", True),` |

Step 6 becomes a **gate** (coral box, `True`): the test-integrity gate decides whether GREEN
can be claimed.

Step 11 (Persist with knowledge items).

| | Current | New |
|---|---|---|
| ES | `("11", "Revisión Bugbot/bot + persistir lecciones", True),` | `("11", "Revisión bot + lecciones como ítems con dominio", True),` |
| EN | `("11", "Bugbot/bot review + persist lessons", True),` | `("11", "Bot review + lessons as knowledge items (domain)", True),` |

## Slide 23 — "Un ejemplo real, de principio a fin" / "A real example, end to end"

Row "Fix + verificar" / "Fix + verify": name the frozen RED.

| | Current | New |
|---|---|---|
| ES (`rows`, 5th) | `"Test RED → fix estructural (no cliente) → regresión no-op + contrato local (wrapper) + dentro de la imagen desplegada."` | `"Test RED (congelado: gate de integridad) → fix estructural → regresión no-op + contrato (wrapper) + imagen desplegada."` |
| EN (`rows`, 5th, line 910) | `"RED test → structural fix (not client) → no-op regression + local contract (wrapper) + inside the deployed image."` | `"RED test (frozen: integrity gate) → structural fix → no-op regression + contract (wrapper) + deployed image."` |

## Slide 30 — "De transportar (tarball) a compartir (S3)" / "From transporting (tarball) to sharing (S3)"

Card B, third bullet: guard v2 replaces "guard both directions".

| | Current | New |
|---|---|---|
| ES | `"Dry-run por defecto; guardia en AMBAS direcciones (sin --delete también se pisa)",` | `"Guardia v2 por fichero: pull conserva lo tuyo (exit 6), push rechaza (exit 4)",` |
| EN | `"Dry-run by default; guard BOTH directions (you clobber without --delete too)",` | `"Guard v2 per file: pull keeps yours (exit 6), push refuses (exit 4)",` |

Card "IDENTITY.md machine-local" / "machine-local IDENTITY.md", add a third bullet (the card
height 1.5 holds three short lines; if it overflows, raise `items_h` from 0.55 to 0.8):

| | New bullet |
|---|---|
| ES | `"Borrar del store = delete.sh (publisher): deja una lápida que las demás máquinas respetan"` |
| EN | `"Deleting from the store = delete.sh (publisher): leaves a tombstone every machine honours"` |

## Slide 14 — "Skills: compatible con Claude Code" / "Skills: compatible with Claude Code"

Card 2 ("Skills"): mention the kit revision line.

| | Current | New |
|---|---|---|
| ES | `".cursor/skills/<n>/SKILL.md con frontmatter name+description. Auto-selección por description."` | `".cursor/skills/<n>/SKILL.md: name+description (+ version del kit). Auto-selección por description."` |
| EN (line 659) | `".cursor/skills/<n>/SKILL.md with frontmatter name+description. Auto-selected by description."` | `".cursor/skills/<n>/SKILL.md: name+description (+ kit version). Auto-selected by description."` |

## Slide 21 — "El agente es un colaborador disciplinado" / "The agent is a disciplined collaborator"

Card "El humano posee" / "The human owns": the third bullet gains the test approval.

| | Current | New |
|---|---|---|
| ES | `"La aprobación del plan",` | `"Aprobar el plan — y cualquier test debilitado",` |
| EN (line 849) | `"Plan approval",` | `"Approving the plan — and any weakened test",` |

## Speaker guides (optional, same pass)

`GUIA_PRESENTACION.md` / `GUIA_PRESENTACION_EN.md`, slide 22 notes: one sentence —
"Desde la revisión 2026-12-06.3 el paso 6 es una puerta: el test en RED se congela y un
script lo comprueba" / "Since revision 2026-12-06.3 step 6 is a gate: the RED test is frozen
and a script checks it." Slide 30 notes: one sentence on guard v2 (both sides edited → the
tool stops and the human merges).
