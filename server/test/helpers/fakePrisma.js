/**
 * In-memory stand-in for the Prisma client operations this backend uses.
 * It models unique constraints (P2002), conditional updateMany, increment /
 * decrement, and rollback when an interactive transaction throws. Transactions
 * are serialised, like a database that takes row locks. It verifies application
 * logic, NOT real PostgreSQL behaviour (isolation, raw SQL, constraints).
 */
const { Prisma } = require("@prisma/client");
const crypto = require("crypto");

const D = (v) => new Prisma.Decimal(v);
const isNum = (v) => v instanceof Prisma.Decimal || typeof v === "number" || typeof v === "bigint";

function cmp(a, b) {
  if (a instanceof Date) return a.getTime() - b.getTime();
  if (typeof a === "bigint" || typeof b === "bigint") return a === b ? 0 : a < b ? -1 : 1;
  if (isNum(a) && isNum(b)) return D(a).cmp(D(b));
  return a === b ? 0 : a < b ? -1 : 1;
}

function matches(row, where = {}) {
  return Object.entries(where).every(([key, cond]) => {
    if (key === "OR") return cond.some((w) => matches(row, w));
    const val = row[key];
    if (cond !== null && typeof cond === "object" && !(cond instanceof Date) && !(cond instanceof Prisma.Decimal)) {
      return Object.entries(cond).every(([op, arg]) => {
        if (op === "gte") return cmp(val, arg) >= 0;
        if (op === "gt") return cmp(val, arg) > 0;
        if (op === "lt") return cmp(val, arg) < 0;
        if (op === "lte") return cmp(val, arg) <= 0;
        if (op === "in") return arg.includes(val);
        throw new Error(`fake prisma: unsupported operator ${op}`);
      });
    }
    return val === cond || (isNum(val) && isNum(cond) && cmp(val, cond) === 0);
  });
}

function applyData(row, data) {
  for (const [k, v] of Object.entries(data)) {
    if (v !== null && typeof v === "object" && !(v instanceof Date) && !(v instanceof Prisma.Decimal)) {
      if ("increment" in v) row[k] = isNum(row[k]) && typeof row[k] !== "number" ? D(row[k]).plus(v.increment) : (row[k] ?? 0) + v.increment;
      else if ("decrement" in v) row[k] = D(row[k]).minus(v.decrement);
      else row[k] = v;
    } else {
      // Real Prisma hands back Decimal for Decimal columns even when a plain number was written.
      row[k] = row[k] instanceof Prisma.Decimal && typeof v === "number" ? D(v) : v;
    }
  }
}

const uniqueError = (target) => Object.assign(new Error(`Unique constraint failed on ${target}`), { code: "P2002", meta: { target } });

function createFake() {
  const db = {
    users: [], wallets: [], transactions: [], otps: [], bankAccounts: [], withdrawals: [], messages: [],
  };
  let lock = Promise.resolve();

  const pick = (row, select) => {
    if (!row) return null;
    if (!select) return { ...row };
    return Object.fromEntries(Object.keys(select).filter((k) => select[k]).map((k) => [k, row[k]]));
  };

  const table = (name, { unique = [], uniqueSets = [], idField = "id" } = {}) => ({
    async findUnique({ where, select, include } = {}) {
      const row = db[name].find((r) => matches(r, where));
      if (!row) return null;
      const out = pick(row, select);
      if (include?.wallet) out.wallet = db.wallets.find((w) => w.user_id === row.id) ?? null;
      if (select?.user) out.user = pick(db.users.find((u) => u.id === row.user_id), select.user.select);
      return out;
    },
    async findFirst({ where, orderBy, select } = {}) {
      let rows = db[name].filter((r) => matches(r, where));
      if (orderBy) {
        const [[f, dir]] = Object.entries(orderBy);
        rows = rows.sort((a, b) => (dir === "desc" ? -1 : 1) * cmp(a[f], b[f]));
      }
      return rows[0] ? pick(rows[0], select) : null;
    },
    async findMany({ where, orderBy, take, select } = {}) {
      let rows = db[name].filter((r) => matches(r, where));
      if (orderBy) {
        const [[f, dir]] = Object.entries(orderBy);
        rows = rows.sort((a, b) => (dir === "desc" ? -1 : 1) * cmp(a[f], b[f]));
      }
      if (take) rows = rows.slice(0, take);
      return rows.map((r) => pick(r, select));
    },
    async create({ data, include }) {
      const row = { id: crypto.randomUUID(), created_at: new Date(), ...data };
      for (const field of unique) {
        if (row[field] != null && db[name].some((r) => r[field] === row[field])) throw uniqueError(field);
      }
      for (const fields of uniqueSets) {
        if (fields.every((f) => row[f] != null) && db[name].some((r) => fields.every((f) => r[f] === row[f]))) throw uniqueError(fields.join(","));
      }
      if (name === "transactions") {
        if (!db.users.some((u) => u.id === row.sender_id) || !db.users.some((u) => u.id === row.receiver_id)) {
          throw Object.assign(new Error("FK"), { code: "P2003" });
        }
      }
      if (name === "otps") row.attempts = row.attempts ?? 0;
      if (name === "users") {
        const { wallet, ...rest } = data;
        delete row.wallet;
        Object.assign(row, rest);
        db[name].push(row);
        if (wallet?.create) db.wallets.push({ id: crypto.randomUUID(), user_id: row.id, balance: D(0), locked_balance: D(0), offline_balance: D(0), offline_release_requested_at: null, ...wallet.create });
        return include?.wallet ? { ...row, wallet: db.wallets.find((w) => w.user_id === row.id) } : { ...row };
      }
      db[name].push(row);
      return { ...row };
    },
    async update({ where, data }) {
      const row = db[name].find((r) => matches(r, where));
      if (!row) throw Object.assign(new Error("not found"), { code: "P2025" });
      applyData(row, data);
      return { ...row };
    },
    async updateMany({ where, data }) {
      const rows = db[name].filter((r) => matches(r, where));
      rows.forEach((r) => applyData(r, data));
      return { count: rows.length };
    },
    async deleteMany({ where }) {
      const before = db[name].length;
      db[name] = db[name].filter((r) => !matches(r, where));
      return { count: before - db[name].length };
    },
    async delete({ where }) {
      const n = (await this.deleteMany({ where })).count;
      if (!n) throw Object.assign(new Error("not found"), { code: "P2025" });
    },
    async upsert({ where, update, create }) {
      const row = db[name].find((r) => matches(r, where));
      if (row) { applyData(row, update); return { ...row }; }
      return this.create({ data: create });
    },
  });

  const snapshot = () => Object.fromEntries(Object.entries(db).map(([k, rows]) => [k, rows.map((r) => ({ ...r }))]));

  const client = {
    _db: db,
    user: table("users", { unique: ["email", "phone"] }),
    wallet: table("wallets", { unique: ["user_id"] }),
    transaction: table("transactions", { unique: ["id"], uniqueSets: [["sender_id", "nonce"]] }),
    otp: table("otps"),
    bankAccount: table("bankAccounts", { unique: ["user_id"] }),
    withdrawal: table("withdrawals"),
    message: table("messages"),
    async $queryRaw() { return [{ "?column?": 1 }]; },
    async $disconnect() {},
    async $transaction(arg) {
      if (Array.isArray(arg)) return Promise.all(arg);
      const run = lock.then(async () => {
        const before = snapshot();
        try {
          return await arg(client);
        } catch (err) {
          Object.assign(db, before);
          throw err;
        }
      });
      lock = run.catch(() => {});
      return run;
    },
  };
  return client;
}

module.exports = { createFake, D };
