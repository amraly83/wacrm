import { afterEach, describe, expect, it } from 'vitest';
import { resolveSchema, schemaOptions } from './schema';

// The schema name is a deployment setting: unset means "the app owns
// public", set means "this instance shares its database with another
// app and wacrm has a private schema". These tests pin the contract,
// including the rejection path, because a bad value reaches Postgres
// as a schema qualifier on every query.

const ORIGINAL = process.env.SUPABASE_SCHEMA;

afterEach(() => {
  if (ORIGINAL === undefined) delete process.env.SUPABASE_SCHEMA;
  else process.env.SUPABASE_SCHEMA = ORIGINAL;
});

describe('resolveSchema', () => {
  it('defaults to public when unset', () => {
    delete process.env.SUPABASE_SCHEMA;
    expect(resolveSchema()).toBe('public');
  });

  it('treats an explicit public the same as unset', () => {
    process.env.SUPABASE_SCHEMA = 'public';
    expect(resolveSchema()).toBe('public');
  });

  it('treats a blank value as unset', () => {
    process.env.SUPABASE_SCHEMA = '   ';
    expect(resolveSchema()).toBe('public');
  });

  it('returns a custom schema name', () => {
    process.env.SUPABASE_SCHEMA = 'wacrm';
    expect(resolveSchema()).toBe('wacrm');
  });

  it('trims surrounding whitespace', () => {
    process.env.SUPABASE_SCHEMA = '  wacrm_prod  ';
    expect(resolveSchema()).toBe('wacrm_prod');
  });

  it('rejects names Postgres would not accept as a plain identifier', () => {
    for (const bad of [
      'wacrm; DROP TABLE x',
      'Wacrm',
      '9lives',
      'a-b',
      'x'.repeat(64),
    ]) {
      process.env.SUPABASE_SCHEMA = bad;
      expect(() => resolveSchema(), bad).toThrow(
        /not a valid Postgres schema name/
      );
    }
  });

  it('scopes schemaOptions to the resolved schema', () => {
    process.env.SUPABASE_SCHEMA = 'wacrm';
    expect(schemaOptions()).toEqual({ db: { schema: 'wacrm' } });
  });
});
