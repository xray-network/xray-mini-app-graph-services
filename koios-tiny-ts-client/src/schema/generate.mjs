// Generates src/schema/schema.ts from the Koios OpenAPI spec.
//
// Usage:
//   node src/schema/generate.mjs              # live spec served by XRAY/Graph
//   node src/schema/generate.mjs spec.json    # local file or another URL
//
// The Koios spec is valid OpenAPI 3.1, but openapi-typescript mistypes some of its patterns. The spec
// is normalized before generation so the output needs no manual edits:
//
// 1. Nullable fields are written as `anyOf: [{ type: X }, { type: "null" }]` with `items` or
//    `properties` next to the `anyOf`. The generator ignores those siblings and emits `unknown[]` or an
//    empty object. They are rewritten as `type: [X, "null"]`, which keeps the inner types.
// 2. Some schemas have `items` or `properties` but no `type`. The type is inferred.
// 3. Many `$ref`s point inside another schema (`#/components/schemas/a/items/properties/b`). The
//    generator turns them into indexed-access chains that fail when a parent is nullable. These
//    references are inlined with a copy of their target.

import fs from "node:fs"
import openapiTS, { astToString } from "openapi-typescript"

const DEFAULT_SPEC = "https://graph.xray.app/output/services/koios/mainnet/api/v1/openapi.json"
const OUTPUT = new URL("./schema.ts", import.meta.url)
const SCHEMA_PREFIX = "#/components/schemas/"

// Keys whose values are example data, not schemas.
const SKIP_KEYS = new Set(["example", "examples", "default", "enum", "const"])

const stats = { nullable: 0, inferred: 0, inlined: 0 }

const loadSpec = async (source) => {
  if (/^https?:\/\//.test(source)) {
    const res = await fetch(source)
    if (!res.ok) throw new Error(`Failed to fetch ${source}: HTTP ${res.status}`)
    return res.json()
  }
  return JSON.parse(fs.readFileSync(source, "utf8"))
}

const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value)

// Visits every object in the spec except example data, children first.
const walk = (node, visit) => {
  if (Array.isArray(node)) {
    node.forEach((item) => walk(item, visit))
    return
  }
  if (!isObject(node)) return
  for (const [key, value] of Object.entries(node)) {
    if (!SKIP_KEYS.has(key)) walk(value, visit)
  }
  visit(node)
}

// 1. anyOf/oneOf [{ type: X, ... }, { type: "null" }] -> type: [X, "null"]
const collapseNullable = (schema) => {
  for (const key of ["anyOf", "oneOf"]) {
    const variants = schema[key]
    if (!Array.isArray(variants) || variants.length !== 2) continue
    const nonNull = variants.filter((variant) => !(isObject(variant) && variant.type === "null"))
    if (nonNull.length !== 1) continue
    const [base] = nonNull
    if (!isObject(base) || typeof base.type !== "string") continue

    const { type, ...rest } = base
    delete schema[key]
    // Keywords inside the branch win over siblings of the anyOf.
    Object.assign(schema, rest)
    schema.type = [type, "null"]
    stats.nullable++
    return
  }
}

// 2. Infer a missing type from items or properties.
const inferType = (schema) => {
  if (schema.type || schema.$ref || schema.anyOf || schema.oneOf || schema.allOf) return
  if (isObject(schema.items)) schema.type = "array"
  else if (isObject(schema.properties)) schema.type = "object"
  else return
  stats.inferred++
}

const resolvePointer = (spec, ref) =>
  ref
    .slice(2)
    .split("/")
    .map((part) => part.replaceAll("~1", "/").replaceAll("~0", "~"))
    .reduce((node, part) => (node === undefined ? undefined : node[part]), spec)

const isDeepSchemaRef = (ref) =>
  typeof ref === "string" && ref.startsWith(SCHEMA_PREFIX) && ref.slice(SCHEMA_PREFIX.length).includes("/")

// 3. Replace references that point inside another schema with a copy of their target.
const inlineDeepRefs = (spec, node, stack = []) => {
  if (Array.isArray(node)) {
    node.forEach((item, i) => (node[i] = inlineDeepRefs(spec, item, stack)))
    return node
  }
  if (!isObject(node)) return node

  if (isDeepSchemaRef(node.$ref) && !stack.includes(node.$ref)) {
    const target = resolvePointer(spec, node.$ref)
    if (!isObject(target)) throw new Error(`Unresolvable $ref: ${node.$ref}`)
    const { $ref, ...siblings } = node
    stats.inlined++
    return inlineDeepRefs(spec, { ...structuredClone(target), ...siblings }, [...stack, $ref])
  }

  for (const [key, value] of Object.entries(node)) {
    if (!SKIP_KEYS.has(key)) node[key] = inlineDeepRefs(spec, value, stack)
  }
  return node
}

const normalize = (spec) => {
  walk(spec, (node) => {
    collapseNullable(node)
    inferType(node)
  })
  inlineDeepRefs(spec, spec)
  return spec
}

const run = async () => {
  const source = process.argv[2] || DEFAULT_SPEC
  const spec = normalize(await loadSpec(source))
  const output = astToString(await openapiTS(spec, { exportType: true, emptyObjectsUnknown: true }))

  const leftovers = output.match(/\["(items|properties)"\]/g)
  if (leftovers) throw new Error(`Generated schema still contains ${leftovers.length} unresolved schema paths`)

  fs.writeFileSync(OUTPUT, output)
  console.log(
    `Generated ${OUTPUT.pathname} from ${source} (Koios ${spec.info?.version}): ` +
      `${stats.nullable} nullable fields, ${stats.inferred} inferred types, ${stats.inlined} inlined refs`
  )
}

run().catch((error) => {
  console.error(error)
  process.exit(1)
})
