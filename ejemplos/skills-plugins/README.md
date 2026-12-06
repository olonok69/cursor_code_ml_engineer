# Skills (y qué pasó con plugins / slash commands)

En Claude Code había tres capas: **tools**, **slash commands** (`.claude/commands/`), **skills**
(`.claude/skills/`), más **plugins/marketplaces**. En Cursor la superficie útil es distinta — y ya no
es “todo falta”: Skills y Marketplace existen.

## 1. Tools

Lo que el agente puede *hacer*: Read/Edit/Write, Shell, Grep, Glob, WebFetch, **Task** (subagentes),
más tools MCP. Control fino: **`permissions.json`** (`mcpAllowlist` / `terminalAllowlist`), **approvals
de Cursor**, **rules** y **hooks**.

## 2. Skills (el mecanismo principal)

Una skill es una carpeta con `SKILL.md` + frontmatter (`name`, `description`). La `description` guía
la **auto-selección**. También se invocan con `/nombre` en Agent chat.

| Scope | Ruta |
|---|---|
| Proyecto (versionable) | `.cursor/skills/<nombre>/SKILL.md` |
| Usuario (todos tus repos) | `~/.cursor/skills/<nombre>/SKILL.md` |
| Interop Claude / Codex | `.claude/skills/`, `.codex/skills/` (Cursor las carga también) |

Ejemplos en esta carpeta:

- [`audit/SKILL.md`](./.cursor/skills/audit/SKILL.md) — npm (`package.json`); demo target: [`../../ex_npm/`](../../ex_npm/)
- [`audit-python/SKILL.md`](./.cursor/skills/audit-python/SKILL.md) — Python (`requirements.txt`); demo target: [`../../ex_app/`](../../ex_app/)
- [`deploy-staging/SKILL.md`](./.cursor/skills/deploy-staging/SKILL.md) — deploy gate; demo target: [`../../ex_staging/`](../../ex_staging/)
- [`day/SKILL.md`](./.cursor/skills/day/SKILL.md) — start/end-of-day shared-record routine (read for shape; scripts in `metodologia/s3-sync/`; revisión del kit en la línea `version:`). `day start` comprueba que el kit instalado está al día (paso 2b) y lee los avisos del *overwrite guard* v2 (mantener la edición local, exit 6 si se editó en los dos lados); `day end` escribe el conocimiento duradero como ítems con `domain` (paso 1b) y pide un refresco del grafo si cambiaron sus entradas. `day start` también refresca la tabla de estado de tickets desde el tracker (paso 3b: el publisher la escribe, el resto solo recibe el resumen), cuenta los fallos del servicio de las últimas 24 h sin descargar nada (paso 3c) y, en el publisher, corre `delete.sh --check`
- [`atlassian/SKILL.md`](./.cursor/skills/atlassian/SKILL.md) — Jira + Confluence de **solo lectura**. ⚠️ La frontera vive en el código: una sola función de red y solo `GET`, con test. Escribir en Confluence es otra herramienta: plan → diff → **OK humano por página** → apply. Tickets: siempre la persona. Herramienta: [`../metodologia/tools/atlassian/`](../metodologia/tools/atlassian/)
- [`evidence/SKILL.md`](./.cursor/skills/evidence/SKILL.md) — evidencia de una ejecución (fuente tal y como estaba, artefacto, resultado, log). ⚠️⚠️ Su primer canario **pasó con versiones equivocadas** (dos subidas idénticas byte a byte); ahora afirma timestamps conocidos. Núcleo y diseño: [`../metodologia/tools/README.md`](../metodologia/tools/README.md)
- [`preview/SKILL.md`](./.cursor/skills/preview/SKILL.md) — un documento en la página real de la app, antes (lo que produjo el entorno) junto a después (tu rama), en local. ⚠️ Necesita setup local (Docker, fichero de entorno dev, acceso cloud de solo lectura) y **no está incluida** en este curso: la skill documenta la forma y los límites. Es una ayuda visual, no una puerta; los documentos de cliente nunca dentro de `data/`

Live (workspace root): `.cursor/skills/` — ver [`DEMO_RUNBOOK.md`](../../DEMO_RUNBOOK.md).

Pack de metodología (revisión `2026-12-06.3`): `kg`, `kg-refresh`, `methodology-plan`, `sanitise-diff`, `day`, `atlassian`, `evidence`, `preview`, `knowledge-capture` (+ reglas `atlassian.mdc`, `no-agent-attribution.mdc`) en
[`../../docs/ai-agents-code-methodology/cursor/skills/`](../../docs/ai-agents-code-methodology/cursor/skills/).

## 3. Slash commands de Claude — no hay copia 1:1

`.claude/commands/<nombre>.md` → `/nombre` **no existe** igual en Cursor.
**Adaptación:** conviértelo en skill (como `audit`). El usuario puede pedir “corre el skill audit”,
tipear `/audit`, o dejar que el agente lo auto-seleccione por `description`.

## 4. Marketplace — sí en Cursor (distinto del de Claude)

```text
/plugin marketplace add …   # Claude Code only — no copies este comando
```

Cursor tiene **`cursor.com/marketplace`**: paquetes instalables de skills + subagents + MCP + hooks +
rules desde la UI del producto. No hay `/plugin install`. Para setups de equipo también sirve:

1. Carpeta versionada `.cursor/` (rules + skills + mcp + hooks + agents), o
2. El starter-kit [`ai-agents-code-methodology`](../../docs/ai-agents-code-methodology/) + bootstrap.

## 5. Subagents

Ver [`../subagents/`](../subagents/) — built-ins + **`.cursor/agents/*.md`** para roles custom.
