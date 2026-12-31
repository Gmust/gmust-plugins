#!/usr/bin/env node
// Validates JSON files against one of the skill's schemas (references/*-schema.json). No dependencies (Node 18+).
// Supports the JSON Schema subset the schemas use: type, enum, const, required, properties, items,
// additionalProperties:false, minItems, pattern, local $ref.
//
//   node validate-json.mjs <schema.json> <file.json>...
//
// Prints [{"file","errors":[...]}]; exit 0 if all valid, 1 if any is invalid or unreadable, 2 on bad usage.
import { readFileSync, realpathSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

export function validate(s, v, path = '$', rootSchema = s, errors = []) {
  if (s.$ref) return validate(resolveRef(rootSchema, s.$ref), v, path, rootSchema, errors);
  const types = s.type === undefined ? null : [].concat(s.type);
  const typeOf = (x) => (x === null ? 'null' : Array.isArray(x) ? 'array' : Number.isInteger(x) ? 'integer' : typeof x);
  if (types && !types.some((t) => t === typeOf(v) || (t === 'number' && typeof v === 'number'))) {
    errors.push(`${path}: expected ${types.join('|')}, got ${typeOf(v)}`);
    return errors;
  }
  if (s.enum && !s.enum.includes(v)) errors.push(`${path}: ${JSON.stringify(v)} not in ${JSON.stringify(s.enum)}`);
  if ('const' in s && s.const !== v) errors.push(`${path}: expected ${JSON.stringify(s.const)}`);
  if (s.pattern && typeof v === 'string' && !new RegExp(s.pattern).test(v)) errors.push(`${path}: does not match ${s.pattern}`);
  if (v && typeof v === 'object' && !Array.isArray(v)) {
    for (const k of s.required ?? []) if (!(k in v)) errors.push(`${path}: missing ${k}`);
    for (const [k, val] of Object.entries(v)) {
      if (s.properties?.[k]) validate(s.properties[k], val, `${path}.${k}`, rootSchema, errors);
      else if (s.additionalProperties === false) errors.push(`${path}: unexpected property ${k}`);
    }
  }
  if (Array.isArray(v)) {
    if (s.minItems && v.length < s.minItems) errors.push(`${path}: fewer than ${s.minItems} items`);
    if (s.items) v.forEach((x, i) => validate(s.items, x, `${path}[${i}]`, rootSchema, errors));
  }
  return errors;
}

function resolveRef(rootSchema, ref) {
  return ref.replace(/^#\//, '').split('/').reduce((o, k) => o[k], rootSchema);
}

// realpathSync: installed through a symlink, argv[1] is the link and import.meta.url the real file.
if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  // CLI only (grade.mjs imports this module): an uncaught error still ends as one JSON line (v1 B2).
  process.on('uncaughtException', (e) => {
    console.log(JSON.stringify({ error: e.message }));
    process.exit(1);
  });
  const [schemaPath, ...files] = process.argv.slice(2);
  if (schemaPath === '--help' || schemaPath === '-h') {
    console.log('Usage: node validate-json.mjs <schema.json> <file.json>...\nPrints [{"file","errors":[...]}]; exit 1 if any file is invalid.');
    process.exit(0);
  }
  if (!schemaPath || files.length === 0) {
    console.log(JSON.stringify({ error: 'usage: validate-json.mjs <schema.json> <file.json>...' }));
    process.exit(2);
  }
  let schema;
  try {
    schema = JSON.parse(readFileSync(schemaPath, 'utf8'));
  } catch (e) {
    console.log(JSON.stringify({ error: `cannot read schema: ${e.message}` }));
    process.exit(1);
  }
  const out = files.map((file) => {
    try {
      return { file, errors: validate(schema, JSON.parse(readFileSync(file, 'utf8'))) };
    } catch (e) {
      return { file, errors: [`cannot read: ${e.message}`] };
    }
  });
  console.log(JSON.stringify(out, null, 2));
  process.exit(out.every((o) => o.errors.length === 0) ? 0 : 1);
}
