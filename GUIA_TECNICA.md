# Cursor — Guía técnica de implementación (curso en tres partes)

> English version: [`GUIA_TECNICA_EN.md`](./GUIA_TECNICA_EN.md).

> Referencia copy-paste para montar cada pieza. Complementa a
> [`GUIA_PRESENTACION.md`](./GUIA_PRESENTACION.md) (el hilo narrativo) con el **cómo**.
> Todos los artefactos ejecutables están en [`ejemplos/`](./ejemplos/);
> [`docs/`](./docs/) es referencia de una instalación real. Volumen Claude Code:
> [`GUIA_TECNICA.md`](https://github.com/olonok69/claude_code_ml_engineer/blob/HEAD/GUIA_TECNICA.md)
> (repo hermano) — misma estructura y numeración de secciones.
>
> **Nota de verificación (2ª revisión):** el contenido específico de Cursor (Skills, Marketplace,
> Subagents, CLI headless, hooks, SDK…) se verificó contra `docs.cursor.com` el **9 de agosto de 2026**.
> Cursor cambia rápido — antes de reutilizar esta guía, revisa si algo se ha vuelto a mover.

## Índice

**Parte 1 — Cursor**

1. [Instalación y CLI](#1-instalación-y-cli)
2. [Memoria: AGENTS.md, rules y Memories](#2-memoria)
3. [Permisos](#3-permisos)
4. [Sesiones entre superficies](#4-sesiones)
5. [Context window](#5-context-window)
6. [Prompt caching](#6-prompt-caching)
7. [MCP](#7-mcp)
8. [Skills y Marketplace](#8-skills-y-marketplace)
9. [Subagents](#9-subagents)
10. [Hooks](#10-hooks)
11. [Automatización: headless, CI, Automations, SDK](#11-automatización)

**Parte 2 — La metodología**

12. [El flujo y el ejemplo real](#12-metodología)
13. [Las herramientas: CodeGraph, Serena, GSD](#13-herramientas-del-método)
14. [Transferir la metodología (starter-kit / de Claude Code a Cursor)](#14-transferir-la-metodología)
15. [Sincronización de máquinas (tarball + S3)](#15-sincronización-de-máquinas)

**Parte 3 — El grafo de conocimiento de tickets (graphify)**

16. [Grafo de conocimiento de tickets](#16-grafo-de-conocimiento-de-tickets)

---

# PARTE 1 — Cursor

## 1. Instalación y CLI

```bash
# Editor: descarga desde cursor.com (macOS / Windows / Linux)

# Cursor CLI (agent) — headless-capable
# macOS / Linux / WSL:
curl https://cursor.com/install -fsS | bash
# Windows PowerShell:
irm 'https://cursor.com/install?win32=true' | iex

# Arrancar
cd tu-proyecto && agent          # primera vez: agent login  (o CURSOR_API_KEY / --api-key)
agent status                     # ¿autenticado?

# Headless / print mode (un prompt, stdout)
agent -p --trust "resume los cambios de esta rama"
agent -p --trust --output-format text "revisa por seguridad los ficheros tocados vs main"
# Edits reales en scripts: añade --force (o --yolo)
# --trust evita el prompt interactivo de Workspace Trust en la primera ejecución headless

# Background/Cloud Agents: cursor.com/agents (o handoff `&` en el producto).
# No uses `agent -p --background` — ese flag no existe en la CLI actual.
```
Comandos útiles en la sesión CLI: `/summarize` (alias `/compress`), `/rewind` (si está habilitado),
modos `/plan` `/ask`, y los del editor (Plan mode, Agent mode, chat). MCP: edita `.cursor/mcp.json`
y gestiona con `agent mcp list|enable|disable|login` (no hay `agent mcp add`). Skills invocables con
`/nombre`. Referencia: `docs.cursor.com/cli`.

---

## 2. Memoria

### `AGENTS.md` (raíz + anidado — gana el más específico)
```
AGENTS.md                    # raíz del repo, sin frontmatter, siempre cargado
<subdir>/AGENTS.md           # más específico: gana sobre el de la raíz al trabajar ahí
```
No hay sintaxis `@ruta/fichero` de import eager en `AGENTS.md` (sí existe dentro de rules `.mdc`, ver
abajo) — usa punteros + que el agente lea el fichero, o mueve ese contenido a una rule.

### `.cursor/rules/*.mdc` — gates y prevalencia
Frontmatter: `description`, `globs`, `alwaysApply`. **Cuatro modos**: Always Apply, Apply Intelligently,
Apply to Specific Files, Apply Manually. Dentro del cuerpo, `@fichero` incluye contenido de otro fichero al
cargar la rule (carga *eager* — cuenta contra el contexto siempre que la rule esté activa):
```yaml
---
description: Gates y prevalencia de tools del proyecto
globs:
alwaysApply: true
---
Antes de tocar código: orienta con la skill `kg` + STATUS.md. Para navegar, `codegraph_explore`
PRIMERO. @../data/changes/SHARP_EDGES.md
```
Recomendado: partir gates en varios `.mdc` (1 concern por regla, <50 líneas), no un único fichero enorme.

### Patrón de dos niveles (ver [`ejemplos/agents-md/`](./ejemplos/agents-md/))
- **Nivel 1** = `AGENTS.md` + rules `alwaysApply` siempre cargados: orientación + punteros de una línea.
  Pequeño.
- **Nivel 2** = ficheros bajo `data/changes/` (`STATUS.md`, `PLAYBOOK.md`, `SHARP_EDGES.md`,
  `TEST_MAP.md`, `CONVENTIONS.md`, `TICKETS.md`, `FOLLOWUPS.md`, `<TICKET>/<TICKET>.md`) que se leen
  bajo demanda.
- **Regla write-once:** cada dato en un único ledger canónico; el core lleva el puntero, no la copia.
- **Nivel 0 (machine-local):** `IDENTITY.md` — qué máquina es esta y qué rol tiene (`publisher` /
  `contributor`) en el registro compartido (§15B). Gitignored, nunca sincronizado: es el único fichero
  que **no** debe ser igual en todas partes.

> **El índice también se queda obsoleto.** Sacar contenido del fichero always-loaded a un fichero
> bajo demanda **no lo actualiza** — hereda la obsolescencia del original y encima *parece* recién
> escrito. Caso real: una lista de 28 entradas ticket→test se movió a `TEST_MAP.md` y el check de
> verificación afirmaba "el fichero tiene 28 entradas". Tenía exactamente 28 — y 28 era el número
> equivocado: en `tests/` había **80** ficheros y la lista se había parado ~40 tickets antes. El
> recuento no podía fallar porque se derivaba de la misma fuente obsoleta que estaba comprobando.
> Verifica una lista movida **contra lo que describe** (el filesystem, el código), nunca contra su
> propia versión anterior.

### Memories — un sistema DISTINTO
Cursor genera Memories automáticamente a partir de tus chats — **no** son ficheros versionables que tú
escribes, y **no** es el mismo mecanismo que la auto-memory de Claude Code (`MEMORY.md`). No copies el
modelo mental de Claude Code a ciegas: trátalas como complemento del patrón de dos niveles, no como
sustituto.

---

## 3. Permisos

```jsonc
// ~/.cursor/permissions.json  y/o  <repo>/.cursor/permissions.json
// Si ambos existen, Cursor CONCATENA los arrays de cada campo.
{
  "mcpAllowlist": [
    "serena:find_symbol",
    "playwright:browser_navigate",
    "codegraph:*"
  ],
  "terminalAllowlist": [
    "git",
    "npm",
    "pytest"
  ]
}
```
Campos reales: **`mcpAllowlist`**, **`terminalAllowlist`**, opcional **`autoRun`** (steering del
clasificador en Auto-review). Formato MCP: `server:tool` con glob (`server:*`, `*:tool`). Cuando el
fichero define una clave, **sustituye** el allowlist de la UI para ese tipo — no uses un campo inventado
`"allow"`. No copies el JSON `mcp__serena__…` de Claude Code: re-implementa la *política* con este
formato. El humano es dueño de push/PR/deploy → no los metas en allowlist a la ligera; refuerza con
rules + hooks (`beforeShellExecution`, §10).

**Nota:** la **Cursor CLI** tiene permisos aparte en `cli-config.json` (`permissions.allow` /
`permissions.deny` con sintaxis `Mcp(server:tool)`, `Shell(…)`, etc.). No mezcles los dos ficheros.

### Las capas que gobiernan el acceso — comparado con Claude Code

1. **`permissions.json`** — `mcpAllowlist` / `terminalAllowlist` (usuario ∪ proyecto).
2. **Approvals de la UI / Run Mode** — confirmación interactiva en el editor.
3. **Rules** — política declarada en prosa (prevalencia, "no push sin pedir"): no vetan por sí solas, pero
   dirigen el comportamiento del agente de forma consistente.
4. **Hooks** — un `beforeShellExecution`/`preToolUse` con `permission: "deny"` (o `exit 2`) veta por
   *contenido*, cosa que el allowlist estático no puede (§10).

> Regla-resumen: **Claude Code gestiona un allowlist de nombres de tool** (`mcp__servidor__tool`);
> **Cursor IDE gestiona lo mismo con `mcpAllowlist: ["server:tool"]`**, reforzado por rules y hooks. La
> *política* — el humano posee lo externo — es idéntica; el mecanismo cambia.

---

## 4. Sesiones

| Necesito… | Herramienta |
|---|---|
| Trabajar en el editor con diffs inline | **Editor Cursor** (chat / Agent mode / Plan mode) |
| Terminal / SSH / servidor sin UI | **Cursor CLI** (`agent`) |
| Tarea larga en la nube, sin editor abierto | **Background / Cloud Agents** (`cursor.com/agents`) |
| Revisión automática de cada PR | **Bugbot** (GitHub/GitLab/Bitbucket) |

El mismo agente y la misma configuración (`AGENTS.md`/rules/MCP/permissions/hooks) funcionan en las tres
superficies interactivas; Bugbot corre solo, sin invocarlo.

> No hay equivalente directo de `claude --teleport` / Remote Control / `/desktop` (el handoff explícito
> entre CLI-terminal y app de escritorio de Claude Code): en Cursor, editor/CLI/nube son puntos de entrada
> independientes al mismo agente, no una sesión que se "traspasa" entre superficies con un comando.

---

## 5. Context window

Referencia completa: [`ejemplos/context/`](./ejemplos/context/). Lo que carga la sesión
antes de tu primer prompt: system/agent prompt (oculto, siempre primero) · rules `alwaysApply` +
`AGENTS.md` (lo controlas tú) · Memories si las hay (sistema distinto — revisa qué se coló) · índice de
tools MCP · luego conversación, ficheros leídos, output de comandos (crece cada turno).

```text
/summarize                     # (alias /compress) resumir y liberar contexto
/rewind                        # volver a un mensaje previo (CLI; si está habilitado)
# + anillo de contexto en el editor: uso por bloque
# + nueva chat / nueva invocación de `agent` entre tareas no relacionadas
```

- Cursor **resume automáticamente** al acercarse al límite (además del `/summarize` manual) — no asumas
  paridad exacta con `/compact <foco>` de Claude Code; el mecanismo de resumen automático es distinto.
- MCP: cada server suma contexto → desactiva los que el proyecto no use (`.cursor/mcp.json`).
- Investigación ruidosa → subagents (§9): el ruido muere fuera; vuelve el resumen.
- `AGENTS.md`/rules: misma regla que en la doc de Claude Code — *si puedes borrarlo sin que el agente se
  equivoque, bórralo*.

---

## 6. Prompt caching

Referencia y demo ejecutable (API de Anthropic, para entender el mecanismo — no expuesto como tal en el
producto Cursor): [`ejemplos/prompt-caching/`](./ejemplos/prompt-caching/)
([`cache_demo.py`](./ejemplos/prompt-caching/cache_demo.py)).

**Mecánica (API):** se cachea un **prefijo contiguo** hasta un breakpoint `cache_control`; jerarquía
estricta `Tools → System → Messages` (un cambio invalida su nivel y los siguientes).

| | Escritura | Lectura |
|---|---|---|
| TTL 5 min (defecto) | 1.25× input | **0.1×** input |
| TTL 1 h (`"ttl": "1h"`) | 2× input | **0.1×** input |

```python
system=[{ "type": "text", "text": STABLE_INSTRUCTIONS,
          "cache_control": {"type": "ephemeral"} }]   # breakpoint AL FINAL de lo estable
messages=[{"role": "user", "content": query}]          # lo variable, DESPUÉS (fuera del cache)
```

Diagnóstico en `response.usage`: `cache_creation_input_tokens` / `cache_read_input_tokens`.
Mínimo cacheable ~1.024 tokens (4.096 en Haiku); máx. 4 breakpoints explícitos.

**En el producto Cursor** no hay mando expuesto (ni env vars como `ENABLE_PROMPT_CACHING_1H`, ni
`cache_control` visible) — aplica lo que decida el proveedor del modelo por debajo. Lo que sí controlas:
`AGENTS.md`/rules pequeños y **estables** (prefijo que no cambia); no editarlos a mitad de sesión; pocos
MCP activos (bloque de tools estable); nueva sesión/chat entre tareas no relacionadas. Si automatizas con la
**Cursor SDK** contra la API de Anthropic directamente (§11), sí aplican las reglas de arriba tal cual.

---

## 7. MCP

Ver [`ejemplos/mcp/mcp.json.example`](./ejemplos/mcp/mcp.json.example). Scopes: **project**
(`.cursor/mcp.json`, versionado) y **user** (`~/.cursor/mcp.json`, editable directamente o vía Settings →
MCP).

```jsonc
// .cursor/mcp.json — edita el JSON (o UI). CLI: agent mcp list|enable|disable|login
// Interpolación: ${env:NAME}, ${workspaceFolder}, ${userHome}
{ "mcpServers": {
    "serena": { "command": "uvx", "args": ["--from", "git+https://github.com/oraios/serena", "serena", "start-mcp-server"] },
    "context7": { "url": "https://mcp.context7.com/mcp" },
    "codegraph": {
      "command": "codegraph",
      "args": ["serve", "--path", "${workspaceFolder}", "--mcp"] },
    "supabase": {
      "command": "npx", "args": ["-y", "@supabase/mcp-server-supabase@latest"],
      "env": { "SUPABASE_ACCESS_TOKEN": "${env:SUPABASE_ACCESS_TOKEN}" } }
} }
```
Tras editar: **recarga/reinicia Cursor** (recomendado; a veces basta Reload Window). Las tools MCP se
permiten/deniegan en `permissions.json` (§3) con `mcpAllowlist` (`server:tool` + glob).

**Los 5 del día a día (Parte 2):** CodeGraph · Serena · Playwright · Context7 · skill `kg` (scripts del
repo). Supabase en el ejemplo de abajo es **opcional** (demo de secreto por env).

**Instalar + verificar en el repo demo:** sigue el runbook
[`AGENT_SETUP_TOOLS.md`](./docs/ai-agents-code-methodology/AGENT_SETUP_TOOLS.md)
(copia operativa en `WORKSPACE/sample-service/AGENT_SETUP_TOOLS.md`). Pasos críticos:

1. Abrir **`sample-service`** como carpeta (o asegurar que su `.cursor/mcp.json` carga).
2. `npm i -g @colbymchenry/codegraph@latest` si `codegraph` no está en PATH → **reiniciar Cursor**.
3. Pin CodeGraph: `"args": ["serve", "--path", "${workspaceFolder}", "--mcp"]`
   (o ruta absoluta si hace falta, p.ej. `D:/repos3/WORKSPACE/sample-service`).
4. Skills `kg`/`kg-refresh` bajo `.cursor/skills/`; scripts en `data/knowledge-graph/`.
5. Reload Window → MCP verde → smoke tests de la tabla en `AGENT_SETUP_TOOLS.md` §D.

> **La config da la capacidad; `AGENTS.md`/rules dan el criterio.** Los MCP servers **no** se instalan en
> `AGENTS.md` — ese fichero es solo prompt, no configuración. Se instalan en `.cursor/mcp.json` /
> `~/.cursor/mcp.json` (o los trae un pack del repo). Pero instalar Serena solo hace que *exista* la tool;
> que el agente **tire de ella sin pedirlo** lo consigue una rule con un *trigger map*: "CodeGraph ANTES de
> leer ficheros enteros; `find_referencing_symbols` SIEMPRE antes de un rename". Es la regla de prevalencia
> de [`metodologia/herramientas.md`](./ejemplos/metodologia/herramientas.md) — la config convierte
> "no tengo la tool" en "la tengo"; la rule convierte "la tengo" en "se usa en el orden correcto".

---

## 8. Skills y Marketplace

**Skill** — `.cursor/skills/<n>/SKILL.md` con frontmatter `name` + `description` (la `description` guía
la auto-selección, igual que en Claude Code). Puede llevar scripts/plantillas en su carpeta.

**Interop directa:** Cursor también lee `.claude/skills/` — **el mismo `SKILL.md` sirve en los dos
productos** sin traducir nada. Es la razón por la que las skills `kg`/`kg-refresh` de la Parte 3 (creadas
originalmente para Claude Code) funcionan igual aquí.

**Marketplace** (`cursor.com/marketplace`): paquetes instalables de skills + subagents + MCP + hooks +
rules, desde la UI del producto. No hay comando `/plugin install`.

```
.cursor/skills/kg/SKILL.md
.cursor/skills/kg-refresh/SKILL.md
.cursor/skills/sanitise-diff/SKILL.md
.cursor/skills/methodology-plan/SKILL.md
.cursor/skills/day/SKILL.md
.cursor/skills/atlassian/SKILL.md     # Jira/Confluence de solo lectura (GET)
.cursor/skills/evidence/SKILL.md      # evidencia de una ejecución, solo lectura
```
Ejemplos reales de skills de proyecto: [`ejemplos/skills-plugins/.cursor/skills/`](./ejemplos/skills-plugins/.cursor/skills/)
(`audit`, `deploy-staging`, `day`, `atlassian`, `evidence`). Pack de metodología con las skills anteriores:
[`docs/ai-agents-code-methodology/cursor/skills/`](./docs/ai-agents-code-methodology/cursor/skills/).

⚠️ **La razón más fuerte para hacer una skill no es la comodidad: es que se cumpla.** Una regla que solo vive en un runbook se degrada en silencio, y nadie ve la degradación. La skill `day` existe porque "pull al empezar, push al terminar" estuvo en nuestro documento de operaciones **meses sin cumplirse**; empaquetarla como rutina invocable la ejecuta y además deja el rastro que hace visible el incumplimiento. Ver §15B.

Desde entonces el parte de `day start` creció dos líneas, ambas de **solo lectura**: el estado de los
tickets refrescado desde el tracker (skill `atlassian`: solo `GET`; crear, editar, comentar o
transicionar tickets sigue siendo de la persona, y actualizar una página de Confluence va por plan →
diff → OK humano por página) y los fallos del servicio de las últimas 24 h, contados sin descargar nada
(skill `evidence`, `discover --list`). Herramientas genericizadas y con tests offline:
[`ejemplos/metodologia/tools/`](./ejemplos/metodologia/tools/).

> **Nota (agosto 2026):** Skills, Marketplace, `.cursor/agents/` y `agent -p` están documentados en
> `docs.cursor.com`. Si una fila de [`ejemplos/README.md`](./ejemplos/README.md) parece antigua, confía
> en la doc oficial y en esta guía.

---

## 9. Subagents

Referencia completa + diagrama: [`ejemplos/subagents/`](./ejemplos/subagents/).

**Nativo:** delegación con contexto **aislado** por subagent — a la sesión principal vuelve solo el
resumen. Se invoca por lenguaje natural o `/nombre`; ejecución en paralelo. Built-ins documentados:
**Explore**, **Bash**, **Browser** (más tipos Task según versión/entorno). Comprueba
`docs.cursor.com/subagents` antes de asumir nombres.

**Subagents custom — ficheros de definición:**
```text
.cursor/agents/<nombre>.md     # proyecto (versionable)
~/.cursor/agents/<nombre>.md   # usuario
# Compat: .claude/agents/ y .codex/agents/ también se cargan
```
Frontmatter típico: `name`, `description`, opcional `model` (`inherit` / slug), `readonly`,
`is_background`. Ejemplo listo: [`ejemplos/subagents/.cursor/agents/refactor-scout.md`](./ejemplos/subagents/.cursor/agents/refactor-scout.md).

**Alternativa ligera:** plantilla de prompt / skill al lanzar (sin fichero de agent):
[`security-reviewer`](./ejemplos/subagents/prompts/security-reviewer.md) ·
[`refactor-scout`](./ejemplos/subagents/prompts/refactor-scout.md). **Gotcha:** el subagent no hereda tu
conversación — el contexto va en el prompt de lanzamiento.

**Lo que NO existe: Agent Teams.** Sin lead+teammates+inbox compartido. El sustituto pragmático es
paralelismo con **Background/Cloud Agents** (`cursor.com/agents`, o handoff `&` en el producto): cada
uno una sesión completa, en su propia rama, **sin mensajería entre agentes**. Particiona el trabajo por
rama/fichero antes de lanzar; un humano (o el agente principal) integra resultados. **No** uses
`agent -p --background` — ese flag no existe en la CLI actual.

| | Subagent | Background / Cloud Agent |
|---|---|---|
| Contexto | Aislado; devuelve un resumen | Sesión completa, async, en su rama |
| Comunicación | Solo resultado → sesión principal | Ninguna entre agentes (sin inbox) |
| Coste | Bajo | Alto (N sesiones completas) |
| Config | `.cursor/agents/*.md`, prompt o skill | `cursor.com/agents` (UI / handoff `&`) |

---

## 10. Hooks

Todo en [`ejemplos/hooks/`](./ejemplos/hooks/). Config en `.cursor/hooks.json` (proyecto) o
`~/.cursor/hooks.json` (usuario):

```jsonc
// hooks.json.example
{ "hooks": {
    "beforeReadFile": [{ "command": "node ./hooks/read_hook.js" }],
    "beforeShellExecution": [{ "command": "node ./hooks/block_external.js" }],
    "afterFileEdit": [
      { "command": "node ./hooks/format_hook.js" },
      { "command": "node ./hooks/tsc.js" }
    ]
} }
```

**Contrato:** payload del evento por **STDIN** · respuesta **JSON** por STDOUT con
`{"permission": "allow"|"deny"|"ask", "user_message"?: string}` — **`exit 2` también bloquea**.
Para demos/gates de handoff usa **`deny`** (`ask` a menudo se ignora en la práctica).
`failClosed`: si el hook crashea, bloquea (postura más estricta que el fail-open implícito de un hook que
no responde en Claude Code).

**Eventos disponibles (más granulares que Claude Code):** `preToolUse`, `postToolUse`, `beforeReadFile`,
`afterFileEdit`, `beforeShellExecution`, `beforeMCPExecution`, `beforeSubmitPrompt`, `stop`, y más.

**Patrón de bloqueo (JS)** — en el repo los scripts son **ESM** (`import` + top-level `await`); el
snippet mínimo abajo es CJS solo para la pizarra:
```js
// beforeReadFile — bloquear .env (versión mínima CJS)
const p = JSON.parse(require("fs").readFileSync(0, "utf8"));
if ((p.path || "").includes(".env")) {
  console.log(JSON.stringify({ permission: "deny", user_message: "Bloqueado: no leas .env" }));
  process.exit(0);
}
console.log(JSON.stringify({ permission: "allow" }));
process.exit(0);
```
Payloads reales: [`pre-log.json`](./ejemplos/hooks/pre-log.json),
[`post-log.json`](./ejemplos/hooks/post-log.json). Ejemplo de veto de handoff:
[`block_external.js`](./ejemplos/hooks/block_external.js) (`beforeShellExecution` → `permission: "deny"`
para push/PR/deploy) — también en
[`docs/ai-agents-code-methodology/cursor/hooks/block-external-git.ps1`](./docs/ai-agents-code-methodology/cursor/hooks/block-external-git.ps1).

---

## 11. Automatización

Ver [`ejemplos/automation/`](./ejemplos/automation/).

**Headless / print mode:**
```bash
agent -p "resume los cambios de esta rama"
agent -p --output-format text "revisa por seguridad los ficheros tocados vs main"
# Preferible a asumir pipe stdin→prompt (no documentado como en Claude Code):
agent -p "Lee app.log (últimas ~200 líneas) y avísame si ves anomalías"
```

**CI/CD:** **Bugbot** (nativo, revisión de PR sin script propio) o Cursor SDK en tu propio GitHub Action —
ver [`github-action-cursor.yml`](./ejemplos/automation/github-action-cursor.yml).

**Automations** (distinto de Background/Cloud Agents) — cron + triggers de eventos: Slack, Linear, PR
merged, PagerDuty. Los **Background/Cloud Agents** (`cursor.com/agents`) son para trabajo async bajo
demanda, no programado.

**Cursor SDK** (`@cursor/sdk`):
```ts
import { Agent } from "@cursor/sdk";

// One-shot (lo que usan sdk.ts / review.ts / query_hook.js)
const result = await Agent.prompt(prompt, {
  apiKey: process.env.CURSOR_API_KEY!,
  local: { cwd },
});

// Multi-turn / stream
const agent = await Agent.create({ apiKey: process.env.CURSOR_API_KEY, local: { cwd } });
const run = await agent.send(prompt);
for await (const ev of run.stream()) {
  // eventos de progreso / resultado
}
```
Para que el agente trabaje en la nube y abra el PR él mismo: `Agent.create({ cloud: { repos, autoCreatePR: true } })`.
Ejemplo completo: [`sdk.ts`](./ejemplos/automation/sdk.ts) ·
[`review.ts`](./ejemplos/automation/review.ts) (revisión automática de PR con la SDK).

> **Patrones:** `Agent.prompt(...)` = one-shot; `Agent.create` + `send` + `stream` = multi-turn.
> Verifica la firma exacta contra `docs.cursor.com` / el README de `@cursor/sdk` si ha pasado tiempo.

---

# PARTE 2 — La metodología

## 12. Metodología

Todo el material profundo (flujo de 11 etapas, ejemplo real end-to-end, prevalencia de tools) está en
[`ejemplos/metodologia/`](./ejemplos/metodologia/). Resumen:

### El flujo real (ver [`metodologia/WORKFLOW.md`](./ejemplos/metodologia/WORKFLOW.md))
Agente = colaborador disciplinado; la autonomía se gana por-decisión. 11 etapas encadenadas por **gates
deterministas**: orientar (skill `kg` + history+status) → triaje inbound en el **contrato de salida** →
regresión vs pre-existente → investigar con **oráculo determinista** (antes de la tirada de pago) →
**Plan mode** + acuerdo → Agent mode: TDD RED→GREEN (el RED queda congelado: `test_integrity_gate.py`) → verificar (unit+scoped+regresión+contrato vía
*wrapper* Y dentro de la imagen desplegada) → documentar → **sanitizar** (skill `sanitise-diff` sobre
líneas añadidas) → handoff (el agente **no** hace push/PR/deploy salvo petición explícita — hook
`beforeShellExecution`/rules; el humano lo hace) → revisión Bugbot + persistir (skill `kg-refresh` si
aplica).
Diagrama: [`metodologia/flow.png`](./ejemplos/metodologia/flow.png) (fuente `flow.mmd`, render
`render_flow.py`). Caso concreto de principio a fin:
[`metodologia/EJEMPLO_REAL.md`](./ejemplos/metodologia/EJEMPLO_REAL.md).

> **El gate outbound son CINCO checks** (no solo "los tests pasan"):
> **(0) validar el instrumento de medida antes de fiarte de él** — todo `_diag_*`/`_sweep_*` que informe una
> decisión de envío se corre primero contra un **caso de respuesta conocida**, y ese resultado se anota junto
> al hallazgo; nunca envuelvas la medición en tu propio `try/except → return False`;
> (1) reproducir en la **etapa real de salida** —el *wrapper* que reconstruye el contrato, no una función
> interna `extract()`—; (2) el JSON local casa con el contrato, y **se verifica sobre la LISTA de miembros,
> nunca sobre un total**; (3) verificarlo **dentro de la imagen desplegada** (descargar/construir la imagen del
> runtime, montar el `src`, re-correr); (4) **mirar la salida** renderizada con los ojos antes del PR — para
> cambios de geometría/highlight, artefactos **antes/después obligatorios**.
> Los tests en verde no son prueba de lo que se despliega. Idéntico en rol al gate de Claude Code — cambia
> solo qué agente lo ejecuta.
>
> **Cinco formas de que un gate verde no pruebe nada** — las cinco nos han mordido:
> **Instrumento roto.** Saltarse el constructor para probar un predicado barato deja sin asignar todo atributo
> que no pensaste en poner; si el método lo lee y tiene su propio `try/except`, el error se traga y vuelve como
> un `False` plausible. El sondeo entonces reporta un "no" uniforme y confiado para **todos** los casos. Canario
> con respuesta conocida, siempre.
> **Total que cuadra.** Un recuento que coincide con lo esperado **no** es un test que pasa: un elemento de más
> y uno de menos se cancelan. Afirma sobre **títulos/ids**, no sobre `len(...)`; y donde el fix tiene dirección
> conocida, mide un **delta** contra baseline (ganados/perdidos), no dos totales. Cuanto más cerca cae un
> número del esperado, **más** sospechoso, no menos.
> **Gate que no podía fallar.** Si el corpus de referencia no contiene ningún ejemplo positivo de la forma que
> acabas de tocar, la pasada limpia demuestra **no-regresión y nada más**. Dilo explícitamente y nombra qué
> sostiene entonces la evidencia de corrección. (Caso real: un detector que dispara en **0 de 190** documentos
> del corpus — `fires=0` se lee idéntico si el código es correcto o si está completamente roto.)
> **Canario que nunca aplicó la perturbación real.** El instrumento puede estar impecable y aun así no probar
> nada, porque lo que le hace al dato **no es lo que hace producción**. Caso real: el test sintético renombró
> los *contenedores* y movió un 4% de los elementos, recuperó el **100%** del mapeo y se dio por "verificado";
> la reconstrucción real cambió algo que el test nunca tocó —los **identificadores de los propios elementos**,
> el 88% de ellos— y la recuperación cayó por debajo del **1%**. Antes de fiarte de un canario en verde, di en
> una frase *qué le hace producción a este dato* y comprueba que el canario hace lo mismo. Si no puedes, el
> gate está **sin probar**: "pasó el test que supe construir" no es "el riesgo está retirado".
> **Gate estructural leído como semántico.** Comprobar que todo está presente, es único y engancha bien no dice
> **nada** sobre si es *correcto*. Caso real: una migración dio parte limpio —todos los grupos casados, ninguno
> perdido, cero huérfanos— mientras el **56%** de los nombres heredados no describía aquello a lo que estaban
> pegados, porque el emparejamiento cayó a un proxy superficial. Un nombre equivocado es **peor** que uno
> ausente: el ausente pregunta, el equivocado responde mal y manda al siguiente al sitio incorrecto. Cuando la
> corrección de un valor es cuestión de **significado**, ningún check automático la retira: programa la lectura
> humana y dilo en la descripción del gate.
>
> **El contrato de salida es un documento vivo.** Cuando un cambio altera lo que se emite, consulta la regla que
> lo gobierna **antes** de diseñar el fix y haz exactamente una de tres cosas: **cumplirla**, **revisarla** como
> parte del mismo cambio, o **registrar** por qué queda fuera de su alcance. Las tres son válidas; **el silencio
> no**. Revisar es normal: que un fix correcto destape que una regla acordada estaba mal es *cómo mejora* el
> contrato. Dos notas prácticas: cita la regla por **identificador estable** (nunca por ruta de fichero — las
> rutas locales no resuelven para quien lo lee en un ticket), y no lo conviertas en un gate de CI: la decisión
> es de **tres valores** y un check binario bloquearía justamente el resultado correcto de "revisar la regla".
>
> **¿De dónde sale el número "esperado"?** "El otro entorno devuelve X" es evidencia **sobre ese entorno**,
> nunca una especificación — y si ese entorno corre el mismo camino de código que estás arreglando, casarlo
> reproduce el bug. Deriva el objetivo de la estructura del documento y del contrato, y dilo claramente cuando
> la expectativa del ticket esté mal (caso real: el ticket decía 12; la respuesta correcta era 13).

### Prevalencia de tools (ver [`metodologia/herramientas.md`](./ejemplos/metodologia/herramientas.md))
Las rules `.cursor/rules/` y `AGENTS.md` no solo dicen *qué* hacer, sino **con qué tool y en qué orden**
(barato→caro, determinista→probabilístico):
```
Orientar     -> skill kg (grafo de tickets) · STATUS.md/ledgers · git · gh   (sin inferencia)
Navegar      -> CodeGraph codegraph_explore (MCP): fuente+rutas+blast radius+cobertura (1 llamada; trátala como YA leída)
Refactor-chk -> Serena find_referencing_symbols (MCP) (desambigua por clase)  OBLIGATORIO antes de renombrar/borrar
Diagnosticar -> oráculo determinista (parser/validador/_diag_*.py)  (sin inferencia, reproducible)
Entorno      -> AWS CLI (CloudWatch, lambda get-function, SQS/DLQ)   (read-only)
Contrato     -> Playwright (MCP) / F12 sobre el endpoint de salida
Desplegado   -> Docker: repro dentro de la imagen del runtime (etapa real = wrapper); tests verdes != lo enviado
Solo al final-> la tirada del agente, para VERIFICAR el fix (no para diagnosticar)
```

### Permisos del método (distinto mecanismo que Claude Code, misma política)
Claude Code: allowlist hand-curated en `settings.local.json` (`mcp__serena__…`). Cursor: (1) **Rules**
— prevalencia y "no push sin pedir"; (2) **Approvals** de la UI/settings; (3) **Hooks** — p. ej.
`beforeShellExecution` para push/PR/deploy. No copies el JSON de `allow` de Claude Code: re-implementa la
*política* con rules + hooks + `permissions.json`.

---

## 13. Herramientas del método

**Setup / smoke de las 5 tools en el repo demo:**  
[`AGENT_SETUP_TOOLS.md`](./docs/ai-agents-code-methodology/AGENT_SETUP_TOOLS.md) ·
`D:\repos3\WORKSPACE\sample-service\AGENT_SETUP_TOOLS.md`.

### CodeGraph ([`ejemplos/codegraph/`](./ejemplos/codegraph/)) — inteligencia de código local (vía MCP)
Índice tree-sitter → SQLite en `.codegraph/` (sin API keys). Devuelve símbolos + rutas de llamada +
blast radius + **flags de cobertura de tests**. Benchmarks: 58% menos tool calls, 22% más rápido.
```bash
codegraph init        # crea .codegraph/ y construye el índice   codegraph sync   # incremental tras editar
codegraph explore "<símbolo|pregunta>"       # fuente + rutas + blast radius, en 1 round-trip
codegraph impact|callers|node <símbolo>      # blast radius / callers / 1 símbolo + trail
```
```jsonc
// .cursor/mcp.json — registro manual, no hay "codegraph install --target=cursor"
{ "mcpServers": { "codegraph": { "command": "codegraph", "args": ["serve", "--path", "<repo>", "--mcp"] } } }
```
Es el **primer** tool de navegación (antes que grep/Read); trata la fuente que imprime como **ya leída**
(no re-abras ese fichero). El MCP **no tiene proyecto por defecto** salvo que fijes `--path`: hazlo y
`codegraph_explore` no necesita `projectPath`; pásalo solo para consultar **otro** repo indexado. En WSL2
`/mnt` el watcher puede perder cambios → `codegraph sync` tras editar.

### Serena ([`ejemplos/serena/`](./ejemplos/serena/)) — navegación semántica vía LSP (MCP)
```jsonc
// .cursor/mcp.json
{ "mcpServers": { "serena": { "command": "uvx", "args": ["--from", "git+https://github.com/oraios/serena", "serena", "start-mcp-server"] } } }
```
Tools clave: `find_symbol` (con `body=true`), `get_symbols_overview`, `search_for_pattern`, y sobre todo
**`find_referencing_symbols`** — el chequeo **preciso** antes de renombrar/borrar: desambigua métodos
homónimos por clase, donde el `impact` plano de CodeGraph los mezcla. Complementa a CodeGraph, no lo
sustituye. La plantilla [`refactor-scout`](./ejemplos/subagents/prompts/refactor-scout.md)
empaqueta el orden CodeGraph→Serena→grep como procedimiento de subagent.

### GSD ([`ejemplos/gsd/`](./ejemplos/gsd/)) — el método hecho tooling, **solo en Claude Code**
Ciclo por fases con estado versionado en `.planning/` y subagentes especializados (`gsd-planner`,
`gsd-plan-checker`, `gsd-executor`, `gsd-code-reviewer`, `gsd-verifier`, `gsd-phase-researcher`) — **no
hay port oficial a Cursor**.

**Equivalente práctico en Cursor:**
```
Plan mode                    -> gate discuss -> plan (el humano aprueba antes de tocar código)
skill methodology-plan       -> rellena la plantilla de plan antes de implementar
Task / subagents + prompt    -> sustituye a los roles gsd-* (planner/executor/verifier)
data/changes/                -> el mismo estado que en Claude Code (no .planning/ de GSD)
```
> **Honestidad — ¿lo usamos aquí?** **No.** Este proyecto no corre GSD (no existe en Cursor) ni su
> equivalente: usa el flujo de 11 etapas + `data/changes/`, más depurado y afinado a fixes por ticket sobre
> un servicio en producción. GSD (Claude Code) tiene más sentido en un **greenfield multi-componente**.

---

## 14. Transferir la metodología

Material real: [`docs/ai-agents-code-methodology/`](./docs/ai-agents-code-methodology/) —

- **Cursor:** [`CURSOR_ADAPTATION.md`](./docs/ai-agents-code-methodology/CURSOR_ADAPTATION.md) +
  superficie [`cursor/`](./docs/ai-agents-code-methodology/cursor/) (`AGENTS.md.example`,
  `hooks.json.example`, `mcp.json.example`, `rules/00-methodology-core.mdc`,
  `rules/01-tool-prevalence.mdc`, `rules/02-gates-and-handoff.mdc`, `skills/kg/`, `skills/kg-refresh/`,
  `skills/methodology-plan/`, `skills/sanitise-diff/`, `skills/day/`, `skills/atlassian/`,
  `skills/evidence/`, `rules/atlassian.mdc`, `hooks/block-external-git.ps1`) +
  [`scripts/bootstrap-cursor-repo.ps1.txt`](./docs/ai-agents-code-methodology/scripts/bootstrap-cursor-repo.ps1.txt)
- Compartido: [`TRANSFER_AND_BOOTSTRAP.md`](./docs/ai-agents-code-methodology/TRANSFER_AND_BOOTSTRAP.md),
  [`templates/CURSOR_WORKING_AGREEMENT_TEMPLATE.md`](./docs/ai-agents-code-methodology/templates/CURSOR_WORKING_AGREEMENT_TEMPLATE.md),
  [`scripts/bootstrap-new-repo.ps1.txt`](./docs/ai-agents-code-methodology/scripts/bootstrap-new-repo.ps1.txt)
- El mismo pack trae [`COPILOT_ADAPTATION.md`](./docs/ai-agents-code-methodology/COPILOT_ADAPTATION.md) —
  este repo no es un caso especial: la disciplina llega a un tercer agente.

**Qué viaja sin cambios:** plan→acuerdo→implementar · verificar en el contrato del consumidor · resolver
la clase general · rastro durable · el humano posee lo externo.

**Qué cambia — la superficie (tabla completa):**
```
CLAUDE.md (+ jerarquía)              -> AGENTS.md + .cursor/rules/*.mdc
Skills ~/.claude/skills/             -> .cursor/skills/ (o ~/.cursor/skills/) — MISMO SKILL.md
Allowlist settings.local.json        -> permissions.json (mcpAllowlist / terminalAllowlist)
Hooks (exit 0/2, stdin JSON)         -> .cursor/hooks.json (permission JSON, stdin/stdout, failClosed)
Plan mode                            -> Plan mode (misma disciplina, mismo nombre)
Subagents (Task) + Agent Teams       -> .cursor/agents/*.md + built-ins — SIN Agent Teams
claude -p (headless)                 -> agent -p (Cursor CLI print mode)
Auto-memory (MEMORY.md)              -> Memories (sistema DISTINTO, no soportar 1:1)
Agent SDK (query/allowedTools)       -> Cursor SDK (Agent.prompt one-shot; Agent.create+send stream)
```

**Bootstrap en el repo destino:**
```powershell
Expand-Archive ai-agent-methodology-package.zip -DestinationPath data/changes
Rename-Item …/scripts/bootstrap-new-repo.ps1.txt bootstrap-new-repo.ps1
pwsh data/changes/ai-agent-methodology/scripts/bootstrap-new-repo.ps1
# crea: STATUS.md · FOLLOWUPS.md · SHARP_EDGES.md · plantillas de handover y QA

# Cursor: AGENTS.md + rules + skills + MCP + hooks
Rename-Item …/scripts/bootstrap-cursor-repo.ps1.txt bootstrap-cursor-repo.ps1
pwsh data/changes/ai-agent-methodology/scripts/bootstrap-cursor-repo.ps1
```
(El script viaja como `.ps1.txt` para esquivar los bloqueos de contenido activo del correo.)

**Fallback sin grafo de tickets** (80% del valor, setup mínimo): `STATUS.md` newest-first + carpetas por
ticket · búsqueda léxica por síntoma/símbolo/campo del contrato · historia de commits (solapamiento de
ficheros) como sustituto ligero del grafo · sección corta de "danger zones".

**Checklist de primer día:** rellenar `STATUS.md` · 3-5 invariantes en `SHARP_EDGES.md` · definir el
contrato de salida · comandos de test scoped · un issue completo con RED→GREEN + verificación de contrato.

---

## 15. Sincronización de máquinas

Dos mecanismos, y **no** compiten: **(A)** tarball+USB para el *bring-up completo* de una
máquina, y **(B)** almacenamiento compartido (S3) para el *registro de ingeniería del día a
día*. (B) es el cambio reciente y es lo que se usa a diario; (A) sigue siendo el camino
cuando hay que levantar una máquina desde cero.

### A. Bring-up completo: tarball + USB (asimétrico)

Procedimiento real (sanitizado) que aplica los mismos principios a una tarea de ops
(ver [`metodologia/machine-sync.md`](./ejemplos/metodologia/machine-sync.md);
runbooks de la instalación real en [`docs/synchro/`](./docs/synchro/)). El runbook original nació en
Claude Code — la tabla de adaptación:
```
Claude Code                          Cursor
Puntero en CLAUDE.md                 Puntero en AGENTS.md / rule on-demand
Bundle ~/.claude (skills + memory)   Skills en .cursor/skills/ o ~/.cursor/skills/; Memories != MEMORY.md
codegraph MCP en ~/.claude.json      Re-pin --path en .cursor/mcp.json en el portátil
/kg-refresh skill Claude             Skill kg-refresh del pack Cursor + mismos scripts kg_refresh.sh
```
No copies a ciegas el tarball de `~/.claude` como "setup Cursor": lleva `data/`, repos git, y reinstala la
superficie `.cursor/` (bootstrap del pack metodología). **Asimétrico:**

```bash
# OUTBOUND (principal -> portátil): COPIA COMPLETA. -h dereferencia el symlink de .aws (crítico);
# se excluyen venvs/node_modules/caches; se omite .gnupg si no existe.
WS=$(ls -d /mnt/*/WORKSPACE 2>/dev/null | head -1)          # DERIVAR la raíz, no asumir
tar -czhf ~/ws-migration-$(date +%Y%m%d).tar.gz \
  --exclude='*/node_modules' --exclude='*/.codegraph' --exclude='*/.venv' --exclude='*/__pycache__' --exclude='*.pyc' \
  -C "$(dirname "$WS")" "$(basename "$WS")" \
  -C /home/$USER .cursor .aws .ssh
# USB: WSL no auto-monta un USB conectado tras arrancar -> sudo mount -t drvfs F: /mnt/f ; copiar, sync,
# y verificar byte a byte (stat -c %s origen destino coinciden) antes de expulsar. El bundle crece (~1.5 GB).
# En destino: bash data/machine-sync/target-setup.sh  -> reinstala el CLI de CodeGraph, actualiza GSD si va
# atrasado, corrige el --path del MCP a la raíz real del portátil (en .cursor/mcp.json), reconstruye el índice.

# INBOUND (portátil -> principal): SOLO DELTA. El código ya está en GitHub.
git fetch origin                                      # única op de red (read-only)
cp data/changes/STATUS.md data/changes/STATUS.md.mainbak   # backup ANTES
tar -xzf "$TARBALL" -C "$REPO"                         # solo los docs gitignored de data/
diff data/changes/STATUS.md.mainbak data/changes/STATUS.md # ¿solo adiciones? quedarse. ¿ediciones propias? STOP
```

**Dos huecos, dos subcomandos idempotentes** (el workspace lleva un grafo `kg` — §16): en un portátil
nuevo, `kg_refresh.sh bootstrap` instala el tooling que no va en el bundle y fija el intérprete (además
re-bootstrap `.cursor/`: MCP `--path`, skills, si esa máquina no lo tenía); y como la memoria del agente
**no** viaja igual que en Claude Code, decide explícitamente qué viaja: `snapshot-memory` la parquea bajo
`data/` (para que viaje) y `restore-memory` la fusiona de vuelta con backup en la principal, antes de
`kg-refresh` — no asumas que las Memories del editor se sincronizan solas. Punto de entrada único para el
agente del portátil: `LAPTOP_START_HERE.md` (restaurar → `bootstrap` → seguir igual → mandar delta). El
grafo es un artefacto **derivado**: se reconstruye donde esté el corpus. ⚠️ **Pero el overlay de nombres
curados sí viaja en ambos sentidos** — vive dentro del árbol generado y no lo regenera nada.

Guardrails (el landing lo conduce **un agente**, con un `INSTRUCTIONS.md` escrito *para* él): solo
no-destructivo (renombrar, no borrar; nunca dos ops de movimiento a la vez en un mount Windows); sin
escrituras git a remoto (nada de push/merge/PR); STOP y preguntar ante ambigüedad; el binario del AWS CLI
**no** va en el bundle (reinstalar en destino + `aws sso login`) — igual el CLI de CodeGraph y el índice
`.codegraph/`, que repone `target-setup.sh`. El humano es dueño de las acciones
externas; el agente prepara y reporta con evidencia (conteos de ficheros, estados de PR).

### B. El registro compartido: `data/` sobre S3

El tarball resuelve **transporte**, no **compartir**. Con una tercera máquina y una segunda
persona aparecen tres costes: el registro es gitignored → **no se puede enlazar** desde un
ticket/PR; moverse degenera en empaquetarlo todo; y cada compañero acaba con **su propio
índice privado** de la misma historia. Runbook completo:
[`docs/synchro/s3-sync/README.md`](./docs/synchro/s3-sync/README.md).

```bash
# Dry-run es el DEFAULT: no se transfiere nada hasta --go
./data-pull.sh            # preview  ->  ./data-pull.sh --go
./data-push.sh            # preview  ->  ./data-push.sh --go
./mount-data.sh           # vista compartida en vivo, SOLO LECTURA (~/s3-<name>-data)
./validate.sh             # una máquina no está lista hasta que imprime MACHINE READY
```

| Regla | Por qué |
|---|---|
| Alcance **por fases**, cada una revisada | Empezó estrecho (`changes/**/*.md` + grafo) y se ensanchó en fases revisadas — **con la firma del dueño en cada salto**. Ensanchar es fácil; retraer, no. ⚠️ **Cada ampliación es un evento de seguridad**: escanea antes, y **canaria el escáner primero** (un escaneo "limpio" no cuenta hasta que el mismo escáner haya pillado un secreto plantado). Después **reconcilia**: un informe de transferencia limpio solo dice *"lo que me pediste enviar, lo envié"*, nunca *"lo que existe está"*. |
| **Escribe por sync, lee por mount de solo lectura** | El almacenamiento de objetos no tiene locking ni rename atómico: un mount escribible corrompe y se descubre semanas después. |
| Dry-run por defecto; `--delete` es opt-in aparte | Un espejo exacto desde una vista local vieja **borra** lo que un compañero acaba de empujar. |
| **Borrar a propósito es una herramienta, con lápida** | `aws s3 sync` no distingue "borrado a propósito" de "falta": un fichero borrado a mano **volvió dos veces** con el siguiente `push` de otra máquina (una grabación de 176 MB). `delete.sh` (solo el publisher, con el baton) borra **un** fichero y añade una lápida a `_deletions.jsonl`, **fuera de toda raíz sincronizada**; cada `pull` lo aparta a `_prepull/<ts>/deleted/` (nunca `rm`) y cada `push` lo excluye. Un `push` que **no puede leer** la lista se niega (`exit 5`): una lista ilegible leída como vacía es justo el bug. Nunca `aws s3 rm` ni `--delete` a mano. |
| Docs = fuente de verdad; el grafo es **derivado** | Los ficheros por ticket casi nunca chocan; el grafo generado es el único punto real de contención → lo publica **una** máquina. ⚠️ "Reconstruir en local" solo vale si el árbol es *puramente* derivado. |
| **"Derivado" es del fichero, no de la carpeta** | Dentro del árbol generado vive un fichero **escrito a mano** (nombres curados) que no regenera nada: al reconstruir sobrevivió **menos del 1%**. Clasifica por fichero — *fuente* / *derivado* / *escrito a mano dentro del derivado* — y trata el tercero como fuente. |
| **Los pares viajan juntos** | El overlay solo vale contra el grafo del que salió, pero el sync compara **objeto a objeto** → grafo nuevo + nombres viejos = nombres en la comunidad equivocada, **sin error**. Sella el overlay con una **huella del grafo**. |
| **Coordinar sin locks** | Pedir rebuild: cada contribuidor escribe **su propio fichero** en `refresh_queue/<utc>-<máquina>.request` (`kg_refresh.sh request`). Claves distintas nunca colisionan. |
| ⚠️⚠️ **La recuperación CADUCA — y cada uno responde de su trabajo** | El versionado se describe siempre como "la red de seguridad", punto. Es media verdad: casi siempre lleva una regla de ciclo de vida que **expira las versiones no actuales a los 30 días**. Una sobrescritura es recuperable **30 días y solo si alguien se da cuenta**; nadie audita los ficheros de nadie. Dilo literal en el onboarding: *baja antes de editar, sube lo que cambiaste, y si desaparece algo tuyo, dilo dentro del mes o se ha ido.* |
| **Los ledgers compartidos son de solo-append** | `STATUS.md`, `FOLLOWUPS.md`… Last-writer-wins sin merge: **reescribir uno borra en silencio la línea de otra persona**, sin conflicto ni error. Añade filas, no reestructures las ajenas. Detectarlo es barato: una línea presente en local y ausente en la copia entrante es borrado deliberado o pisotón → un aviso en el `pull` casi no tiene falsos positivos. Es la **visibilidad** que el versionado no da: hace la pérdida *recuperable*, no *advertida*. ⚠️⚠️ **Construimos ese chequeo exacto y aun así perdimos trabajo** — ver la fila siguiente. |
| **En divergencia manda el almacén compartido** | *"Yo lo tengo en local"* deja de ser argumento en cuanto la versión de otro es la publicada. Acuérdalo **antes**: el instinto va al revés, porque tu copia es la que ves. |
| ⚠️⚠️ **Protege AMBAS direcciones — el `pull` te pisa a ti, el `push` pisa a tu compañero** | El chequeo en el `pull` es el que todo el mundo construye, porque protege a quien lo ejecuta. Es **la mitad del problema**. Medido: dos máquinas editaron el ledger la misma tarde; el segundo `push` reemplazó el primero entero — **11 líneas perdidas, sin conflicto, sin error, y nada en la máquina que empujó parecía mal después.** Pasó un día sin que nadie lo viera. Un `pull` puede avisarte *a ti*; un `push` destruye evidencia en **una máquina que tú nunca miras**. Protege también el `push`: antes de subir un fichero compartido, comprueba si la copia publicada se movió desde tu última sincronización, y **rechaza (`exit 4` / `REFUSED`)** — no avises: un aviso en un preview de 60 líneas es exactamente lo que se pasa por alto. Escape: `--allow-clobber` — publícalo *y* la razón para no usarlo. |
| ⚠️ **Un fichero por máquina necesita EXACTAMENTE un escritor, forzado en la herramienta** | Partir un ledger compartido en un fichero por máquina elimina la contención *por diseño* — y la herramienta puede romperlo igual. La nuestra subía el fichero de **todas** las máquinas, incluida su copia permanentemente vieja de la de otro, revirtiendo en silencio el registro de esa persona. **El primer síntoma no fue un fichero corrupto: fue una conclusión equivocada sobre una persona** — con su registro borrado, el panel decía que nunca había cerrado su día. Sí lo había cerrado. Antes de concluir que un compañero se saltó un paso, comprueba si tu propia herramienta se comió la evidencia. |
| ⚠️ **Un guardia que grita en falso el primer día enseña a la gente a saltárselo** | Nuestro guardia de `push` comparaba solo marcas de tiempo, y habría rechazado el primerísimo `push` de un compañero —sobre ficheros que acababa de bajar y tenía byte a byte— porque su log aún no registraba ningún `pull` real. Ahora pregunta: *¿esta subida cambiaría realmente el objeto publicado?* **La tasa de falsos positivos de un guardia es una propiedad de seguridad, no un detalle de usabilidad**: cada rechazo espurio gasta credibilidad, y el override que la gente aprende (`--allow-clobber`) es justo el que provoca el incidente. |

**Lo específico de agentes — la máquina tiene rol.** En cuanto el mismo registro es
alcanzable desde varias máquinas con permisos distintos, la sesión debe saber **dónde está y
qué puede hacer** *antes* de actuar; si no, una máquina *contributor* republicará el grafo
compartido —lo único que no debe hacer— y lo reportará como trabajo hecho. Cada máquina
declara `MACHINE_NAME`/`MACHINE_ROLE` en su `config.env`, `identity.sh --write` genera un
`IDENTITY.md` **machine-local** (con checks en vivo: cuenta autenticada, bucket alcanzable,
mount presente) y el `AGENTS.md` **apunta a él**, así que toda sesión lee su rol primero.
`IDENTITY.md` es el único fichero que **no** debe ser igual en todas partes: gitignored,
nunca sincronizado, nunca empaquetado.

**Y el hábito necesita un mecanismo, no un párrafo.** Todo lo anterior son *reglas*, y las reglas en
un runbook se degradan en silencio. Las nuestras lo hicieron: "pull al empezar, push al terminar"
estuvo en el documento de operaciones **durante meses sin cumplirse**, justo en la máquina que
publicaba. Nada registraba una sincronización, así que nada podía mostrar la deriva.

La solución: empaquetar los dos momentos en una rutina invocable — `day start` / `day end` —
consciente del rol. Ejemplo:
[`ejemplos/skills-plugins/.cursor/skills/day/SKILL.md`](./ejemplos/skills-plugins/.cursor/skills/day/SKILL.md);
scripts:
[`ejemplos/metodologia/s3-sync/`](./ejemplos/metodologia/s3-sync/). Empieza por
`config.env.example`: genericizar los once scripts cambió **una línea en un fichero**.

Léela por la forma, no por los comandos. Cada paso peligroso responde primero una pregunta —
*¿hay trabajo local sin publicar?, ¿qué sobrescribe este pull?, ¿puede esta máquina publicar el
artefacto derivado?* — y donde es ambiguo **se detiene y pregunta**. Una rutina que resuelve sola
el caso ambiguo es justo la que acaba destruyendo el trabajo de otro. El rastro de sync es lo que
hizo detectables los dos fallos anteriores.

> **Antes del primer push compartido:** limpiar credenciales incrustadas en los docs. No es
> hipotético — las notas de investigación capturan URLs firmadas y tokens **a propósito**,
> como evidencia de un bug, y son exactamente las cadenas que no quieres en almacenamiento
> compartido. Pasar el escáner de sanitización (skill `sanitise-diff`) sobre **todo** el
> registro, no sobre un diff.

> ⚠️⚠️ **Un guardia de seguridad puede desactivar en silencio el instrumento que prueba el hábito.**
> Añadimos un snapshot previo al `pull` para hacerlo reversible —un guardia genuinamente bueno— y
> este instalaba su propio `trap ... EXIT` para limpiar un temporal. Bash mantiene **un solo** trap
> EXIT, así que reemplazó al que escribía el log de sincronización. El bloque del snapshot solo
> corre en la ruta real (`--go`), de modo que **los dry-run siguieron registrando y todos los `pull`
> reales quedaron sin registrar durante dos días**, mientras la columna "último pull" seguía llena y
> perfectamente plausible.
>
> Dos cosas generalizan. Primero, **pregunta qué más reclama el mismo recurso de ranura única** al
> añadir un guardia: el trap EXIT, `$?`, un contexto `set -e`. Segundo, **la ruta real y la ruta de
> ensayo son código distinto, y solo una se ejercita a la ligera** — un instrumento que funciona en
> dry-run no está probado.
>
> El aislamiento también merece copiarse: una línea marcador añadida al log sobrevivió a un `pull`
> real **byte a byte**, lo que descartó *"se escribió y luego se sobrescribió"* y probó *"nunca se
> escribió"*. Un conteo de líneas no habría distinguido ambas.

> ⚠️ **Mide una optimización antes de citarla.** Restringir el barrido al único directorio que
> cambia a diario se predijo como pasar el chequeo "de dos minutos a segundos". Medido:
> **212s → 123s, un 40%** — la mayor parte del coste estaba *dentro* de ese directorio. Una
> optimización citada de intuición se convierte en dato documentado con un solo copy-paste, y de ahí
> pasa al onboarding. Mídela una vez, escribe el número y ponle fecha.

---

# PARTE 3 — El grafo de conocimiento de tickets (graphify)

## 16. Grafo de conocimiento de tickets

**Tecnología: `graphify` — no CodeGraph.** CodeGraph es solo la analogía (mismo rol, otro dominio): si
CodeGraph indexa el *código*, este grafo indexa la **memoria del proyecto** — writeups por ticket, "sharp
edges", runbooks, notas de memoria. El pipeline de build se generó originalmente **en Claude Code**; hoy
la consulta y el refresco viven como skills, portables sin cambios. Todo el material real está en
[`docs/knowledge-graph/`](./docs/knowledge-graph/): [`design.md`](./docs/knowledge-graph/design.md) (diseño
de la Fase 1, un spike con decisión keep/extend/replace), scripts, tests, manifest y la salida real.
Resumen narrativo adicional: [`docs/KNOWLEDGE_GRAPH.md`](./docs/KNOWLEDGE_GRAPH.md).

### Las piezas

| Pieza | Qué es |
|---|---|
| `kg` (skill) | Consulta: `explain` / `path` / `find` — determinista, **sin LLM** |
| `kg-refresh` (skill) | Reconstruye el grafo: `prepare` → extracción semántica → `finalize` |
| [`kg_query.sh`](./docs/knowledge-graph/kg_query.sh) | Envoltorio de `graphify explain`/`path` sobre `output/graph.json` + `find` (descubrir nombres de nodo); resuelve intérprete y ruta del grafo, limpia warnings |
| [`kg_refresh.sh`](./docs/knowledge-graph/kg_refresh.sh) | Bookends deterministas: `prepare` / `finalize` / `bootstrap` / `snapshot-memory` / `restore-memory` |
| [`build_manifest.py`](./docs/knowledge-graph/build_manifest.py) / [`stage_corpus.py`](./docs/knowledge-graph/stage_corpus.py) | Enumeran y montan el corpus con nombres provenance-preserving (`tkt-103__tkt-103.md`, `hub__STATUS.md`, `memory__x.md`) |
| `test_kg_corpus.py` · `test_kg_query.py` · `test_kg_refresh.py` | Los bookends están **testeados** — el pipeline es infraestructura, no un one-off |
| [`manifest.txt`](./docs/knowledge-graph/manifest.txt) | El corpus explícito y diffeable (~116 ficheros, ~196k palabras) |

**¿`kg` es un slash command o una skill? Skill** — el mecanismo de invocación por nombre (`/kg` en Claude
Code, `kg` en Cursor) no distingue por sí solo. Lo que lo hace skill: lleva **assets** (los shell
wrappers), tiene **`description`** para que el agente se auto-seleccione en la etapa de orientar sin que
la escribas, y `kg-refresh` **orquesta un paso del propio agente** (la extracción semántica) — un slash
command es solo un prompt guardado. Las definiciones (`SKILL.md`) viven **a nivel de usuario, fuera del
repo**: `~/.cursor/skills/kg/`, `~/.cursor/skills/kg-refresh/` (o `~/.claude/skills/…` — **mismo
fichero**, ambos productos lo leen). Ubicación deliberada: (1) **confidencialidad** — nada del KG vive en
rutas committeables; (2) **alcance** — user-level la hace disponible en cualquier sesión de la máquina,
coherente con que el grafo indexa también memoria del agente. Y como la config de usuario viaja en el
tarball outbound del machine-sync (§15), las skills llegan al portátil con la copia completa; el grafo
(derivado) se reconstruye allí con `bootstrap` + `kg-refresh`.

### Construir y consultar

```bash
# construir / refrescar (el único paso con el agente es la extracción semántica, con subagentes en paralelo)
kg_refresh.sh prepare        # manifest -> stage _corpus/ -> copiar a un scratch FUERA del repo
                              # extracción de nodos/aristas + clustering -> HTML/JSON/reporte
kg_refresh.sh finalize       # copiar artefactos a output/ + leak-check (nada fuera de data/)

# consultar (cero LLM: kg_query.sh lee output/graph.json directamente)
kg explain <ticket|tema>     # vecinos de un nodo    (graphify explain)  <- el uso más común
kg path <A> <B>              # camino más corto A<->B (graphify path)
kg find <substr>             # descubrir el nombre exacto de un nodo
```

**Gotcha que sostiene el pipeline:** `graphify` respeta `.gitignore` y todo `data/` lo está → correr el
detector in situ encuentra 0 ficheros; el corpus se monta en un scratch fuera del repo y los artefactos
se copian de vuelta. **Por eso `kg-refresh` es una skill y no un script:** el paso semántico es un paso
del agente; los bookends son deterministas.

### La salida real (ver [`output/`](./docs/knowledge-graph/output/))

- [`graph.html`](./docs/knowledge-graph/output/graph.html) — visualización **vis-network interactiva**:
  búsqueda de nodos, panel de info, filtro por comunidad. La captura para el deck se regenera con
  [`presentacion/capture_kg_graph.py`](./presentacion/capture_kg_graph.py) → `presentacion/kg_graph.png`
  (mismo grafo real, reutilizado sin cambios entre los dos volúmenes del curso).
- `graph.json` — NetworkX node-link; aristas **tipadas** (`relation`) con `confidence`
  (`EXTRACTED`/`INFERRED` + score). Es lo que lee `kg_query.sh`.
- [`GRAPH_REPORT.md`](./docs/knowledge-graph/output/GRAPH_REPORT.md) — el informe de auditoría:
  **507 nodos · 672 aristas · 35 comunidades**; **92% `EXTRACTED`** · 7% `INFERRED` (confianza media 0.7);
  god-nodes (los tickets estructurales, onboarding gratis) y "surprising connections" (lecciones gemelas
  que nadie había conectado a mano). Las comunidades mapean a zonas de peligro reales
  ("Letter-End & Run-in Titles", "Title Detection Failures", "PDF Extractor Cascade"…).

### Enganche y ciclo de vida

Enganchado a la regla **history-first** de `.cursor/rules/00-methodology-core.mdc` (etapa 1, Orientar):
corre `kg explain <ticket|tema>` *antes* de hacer grep en `data/changes/`; una llamada saca los tickets
relacionados + la zona de peligro a leer (apunta a *qué leer*, no lo sustituye). Honestidad: la ganancia
real es **recall en zonas densas**; `EXTRACTED` = fiable, `INFERRED` = pista a verificar. En la instalación
real todo vive bajo `data/` gitignored (los nodos llevan nombres internos → interno; compartir fuera =
pasada de sanitización aparte). Es un artefacto **derivado**: se reconstruye donde esté el corpus (§15, con
`bootstrap` / `snapshot-memory` / `restore-memory` cerrando el círculo).

> ⚠️ **Corrección: "derivado" es una propiedad del fichero, no de la carpeta.** Esta guía decía que el
> grafo "nunca viaja entre máquinas" porque se reconstruye. Eso vale **solo mientras reconstruir sea sin
> pérdida**, y dejó de serlo: dentro del árbol generado vive un fichero **escrito a mano** — los nombres
> curados de cada comunidad — que no lo regenera nada. Al reconstruir, los identificadores internos del
> grafo se derivan de cero, así que los nombres dejan de enganchar: medido en una reconstrucción real,
> **sobrevivió menos del 1%**, y aun corrigiendo la causa de fondo solo ~38%. Rehacerlos es una hora de
> criterio, no un comando. Clasifica **por fichero**: *fuente*, *derivado*, y **"escrito a mano pero
> dentro del árbol derivado"** — el tercero se trata como fuente: viaja siempre.
>
> Y como el overlay de nombres solo tiene sentido contra el grafo exacto del que salió, mientras que
> `aws s3 sync` compara **cada objeto por separado**, una máquina puede acabar con grafo nuevo y nombres
> viejos. Eso no da error: da **nombres pegados a la comunidad equivocada**. Se sella el overlay con una
> **huella del grafo** contra el que se construyó y el chequeo de salud falla en ruidoso si no coinciden.
> Un sync fichero-a-fichero no sabe expresar atomicidad; la comprobación tiene que vivir en el dato.

> **Coste — honesto, y por qué compensa.** "Sin LLM en la consulta" **no** es "gratis": el razonamiento caro
> se paga **una vez** al construir el grafo (`kg-refresh`, con subagentes); cada consulta `kg` es luego un
> algoritmo determinista sobre `graph.json` → **cero inferencia**, con el único coste de que el agente lee
> un output corto (como un `grep`) — coste **menor y dirigido**, no cero. El coste de construir (grafo,
> oráculos, skills deterministas) se **amortiza**: es inversión → sin inferencia por consulta, respuestas
> **deterministas y reproducibles** (mejor resultado), razonamiento caro sustituido por lookup barato →
> **ahorro de tiempo y dinero** por tarea. Se paga una vez, se cobra en cada uso — desde cualquiera de los
> dos agentes.
