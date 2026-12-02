// ═══════════════════════════════════════════════════════════════
// crmController.js — Anakyn CRM เฟส 1 (สมาชิก / แต้ม / สิทธิพิเศษ / ระดับ / แพ็กเกจ / QR)
//
// กฎเหล็ก: แต้มเปลี่ยนได้ผ่านฟังก์ชัน crm_* ในฐานข้อมูลเท่านั้น
//   (ดู db/migration_crm_001_core.sql และ migration_crm_002_choco_parity.sql) — ไฟล์นี้ไม่คำนวณแต้มเอง และไม่ UPDATE ช่องแต้มตรง ๆ
//   ค่าที่มาจากหน้าเว็บเชื่อได้แค่ "ยอดเงิน/รหัส" ส่วนแต้มที่ได้ฐานข้อมูลเป็นคนคิด
// ═══════════════════════════════════════════════════════════════
const pool = require("../config/db");

// ฟังก์ชัน crm_* โยน error รหัส P0001 พร้อมข้อความภาษาไทยที่โชว์ให้พนักงานเห็นได้เลย
function fail(res, err, fallback) {
  if (err && err.code === "P0001") return res.status(400).json({ error: err.message });
  if (err && err.code === "23505") {
    const dup = {
      uq_crm_ledger_sale_earn: "บิลนี้ให้แต้มไปแล้ว",
      uq_customers_member_phone: "เบอร์โทรนี้เป็นสมาชิกอยู่แล้ว",
      uq_customers_line_user: "บัญชี LINE นี้ผูกกับสมาชิกคนอื่นแล้ว",
    }[err.constraint];
    return res.status(409).json({ error: dup || "ข้อมูลซ้ำกับที่มีอยู่แล้ว" });
  }
  if (err && (err.code === "22P02" || err.code === "22003")) return res.status(400).json({ error: "รูปแบบข้อมูลไม่ถูกต้อง" });
  console.error(err);
  return res.status(500).json({ error: fallback });
}

const cleanPhone = (v) => String(v || "").replace(/[^0-9+]/g, "");
const toInt = (v, d) => { const n = parseInt(v, 10); return Number.isFinite(n) ? n : d; };

const MEMBER_COLS = `c.id, c.member_code, c.full_name, c.phone, c.email, c.birth_date, c.gender, c.address,
  c.anniversary_month, c.anniversary_day, c.ring_size, c.pref_metal, c.pref_gems, c.notes,
  c.line_user_id IS NOT NULL AS line_linked, c.line_display_name, c.line_picture_url,
  c.marketing_consent, c.member_status, c.member_since, c.crm_tier_since, c.crm_tier_expires_at,
  c.crm_points_earned, c.crm_points_used, (c.crm_points_earned - c.crm_points_used) AS points_available,
  c.crm_spend_carry, c.crm_total_spend, c.crm_visit_count, c.crm_last_visit_at,
  t.level AS tier_level, t.name_th AS tier_name, t.card_color AS tier_card_color, t.foil_color AS tier_foil_color`;

// ── สมาชิก ─────────────────────────────────────────────────────

// GET /api/crm/members?search=&tier=&page=&limit=
async function listMembers(req, res) {
  const search = String(req.query.search || "").trim();
  const tier = toInt(req.query.tier, null);
  const limit = Math.min(Math.max(toInt(req.query.limit, 20), 1), 100);
  const page = Math.max(toInt(req.query.page, 1), 1);
  const where = ["c.is_member"]; const args = [];
  if (search) { args.push(`%${search}%`); where.push(`(c.full_name ILIKE $${args.length} OR c.phone ILIKE $${args.length} OR c.member_code ILIKE $${args.length})`); }
  if (tier) { args.push(tier); where.push(`t.level = $${args.length}`); }
  try {
    const base = `FROM customers c LEFT JOIN crm_tiers t ON t.id = c.crm_tier_id WHERE ${where.join(" AND ")}`;
    const total = await pool.query(`SELECT count(*)::int AS n ${base}`, args);
    const { rows } = await pool.query(
      `SELECT ${MEMBER_COLS} ${base} ORDER BY c.crm_last_visit_at DESC NULLS LAST, c.member_since DESC
       LIMIT $${args.length + 1} OFFSET $${args.length + 2}`, [...args, limit, (page - 1) * limit]);
    res.json({ total: total.rows[0].n, page, limit, members: rows });
  } catch (err) { fail(res, err, "ไม่สามารถโหลดรายชื่อสมาชิกได้"); }
}

// GET /api/crm/members/lookup?q=   (หน้าพนักงาน: เบอร์โทร / รหัสสมาชิก ตรงตัว)
async function lookupMember(req, res) {
  const q = String(req.query.q || "").trim();
  if (!q) return res.status(400).json({ error: "กรุณากรอกเบอร์โทรหรือรหัสสมาชิก" });
  try {
    const { rows } = await pool.query(
      `SELECT ${MEMBER_COLS} FROM customers c LEFT JOIN crm_tiers t ON t.id = c.crm_tier_id
       WHERE c.is_member AND (c.phone = $1 OR upper(c.member_code) = upper($2)) LIMIT 1`, [cleanPhone(q), q]);
    if (!rows[0]) return res.status(404).json({ error: "ไม่พบสมาชิก" });
    res.json(rows[0]);
  } catch (err) { fail(res, err, "ค้นหาสมาชิกไม่สำเร็จ"); }
}

// GET /api/crm/members/:id   (โปรไฟล์ + ประวัติล่าสุด + สิทธิ์ที่ถืออยู่ + wishlist + ความยินยอมล่าสุด)
async function getMember(req, res) {
  const id = req.params.id;
  try {
    const m = await pool.query(
      `SELECT ${MEMBER_COLS} FROM customers c LEFT JOIN crm_tiers t ON t.id = c.crm_tier_id WHERE c.id = $1 AND c.is_member`, [id]);
    if (!m.rows[0]) return res.status(404).json({ error: "ไม่พบสมาชิก" });
    await pool.query("SELECT crm_refresh_tier($1)", [id]).catch(() => {});   // ครบอายุระดับ → รักษา/ลดระดับ ตอนเปิดดู
    const [ledger, reds, wish, consents, pkgs] = await Promise.all([
      pool.query(`SELECT l.id, l.type, l.points, l.amount_baht, l.carry_after, l.receipt_ref, l.reason, l.created_at, l.reverses_id,
                         u.full_name AS by_name, EXISTS (SELECT 1 FROM crm_point_ledger x WHERE x.reverses_id = l.id) AS cancelled
                  FROM crm_point_ledger l LEFT JOIN users u ON u.id = l.created_by
                  WHERE l.customer_id = $1 ORDER BY l.id DESC LIMIT 30`, [id]),
      pool.query(`SELECT r.id, r.code, r.status, r.points_spent, r.issued_at, r.expires_at, r.used_at, r.qty_total, r.qty_used,
                         r.source, r.member_package_id, w.id AS reward_id, w.name_th, w.kind
                  FROM crm_redemptions r JOIN crm_rewards w ON w.id = r.reward_id
                  WHERE r.customer_id = $1 ORDER BY r.id DESC LIMIT 100`, [id]),
      pool.query(`SELECT id, title, note, product_id, created_at FROM crm_wishlist WHERE customer_id = $1 ORDER BY id DESC`, [id]),
      pool.query(`SELECT DISTINCT ON (kind) kind, granted, version, channel, created_at FROM crm_consents
                  WHERE customer_id = $1 ORDER BY kind, created_at DESC`, [id]),
      pool.query(`SELECT mp.id, mp.package_id, k.name_th, mp.points_spent, mp.opened_at, mp.expires_at
                  FROM crm_member_packages mp JOIN crm_packages k ON k.id = mp.package_id
                  WHERE mp.customer_id = $1 ORDER BY mp.id DESC LIMIT 30`, [id]),
    ]);
    const m2 = await pool.query(
      `SELECT ${MEMBER_COLS} FROM customers c LEFT JOIN crm_tiers t ON t.id = c.crm_tier_id WHERE c.id = $1`, [id]);
    // ความคืบหน้าระดับสมาชิก (หน้า "ระบบสมาชิก" ของพนักงาน) — ใช้สูตรนับยอดเดียวกับ crm_refresh_tier
    const tp = await pool.query(
      `SELECT t.level, t.name_th, t.tagline_th, t.benefits, t.valid_days, t.up_spend, t.up_window_days, t.keep_spend, t.keep_window_days,
              n.name_th AS next_name, d.name_th AS down_name,
              CASE WHEN t.up_spend IS NULL OR n.name_th IS NULL THEN NULL
                   ELSE crm_spend_since(c.id, c.crm_tier_ledger_mark,
                          CASE WHEN t.up_window_days IS NULL THEN NULL ELSE now() - make_interval(days => t.up_window_days) END) END AS up_spent,
              CASE WHEN t.keep_spend IS NULL OR c.crm_tier_expires_at IS NULL THEN NULL
                   ELSE (SELECT COALESCE(sum(l.amount_baht), 0) FROM crm_point_ledger l
                          WHERE l.customer_id = c.id AND l.type IN ('earn','cancel') AND l.amount_baht IS NOT NULL
                            AND (t.keep_window_days IS NULL OR l.created_at >= c.crm_tier_expires_at - make_interval(days => t.keep_window_days))) END AS keep_spent
       FROM customers c JOIN crm_tiers t ON t.id = c.crm_tier_id
       LEFT JOIN LATERAL (SELECT name_th FROM crm_tiers WHERE level > t.level AND is_active ORDER BY level LIMIT 1) n ON TRUE
       LEFT JOIN crm_tiers d ON d.level = t.down_to_level AND d.is_active
       WHERE c.id = $1`, [id]);
    const num = (v) => (v === null || v === undefined ? null : Number(v));
    const tier = tp.rows[0] ? { ...tp.rows[0], up_spend: num(tp.rows[0].up_spend), keep_spend: num(tp.rows[0].keep_spend),
      up_spent: num(tp.rows[0].up_spent), keep_spent: num(tp.rows[0].keep_spent) } : null;
    res.json({ member: m2.rows[0], tier, ledger: ledger.rows, redemptions: reds.rows, wishlist: wish.rows, consents: consents.rows, packages: pkgs.rows });
  } catch (err) { fail(res, err, "ไม่สามารถโหลดข้อมูลสมาชิกได้"); }
}

const PROFILE_FIELDS = ["full_name", "email", "birth_date", "gender", "address", "anniversary_month", "anniversary_day",
  "ring_size", "pref_metal", "pref_gems", "notes"];

// POST /api/crm/members   body: { phone, full_name, customer_id?, accept_terms, marketing_consent, ...โปรไฟล์ }
async function registerMember(req, res) {
  const b = req.body || {};
  const phone = cleanPhone(b.phone);
  if (phone.length < 9) return res.status(400).json({ error: "กรุณากรอกเบอร์โทรให้ถูกต้อง" });
  if (!b.customer_id && !String(b.full_name || "").trim()) return res.status(400).json({ error: "กรุณากรอกชื่อ" });
  if (!b.accept_terms) return res.status(400).json({ error: "ต้องให้ลูกค้ายอมรับข้อกำหนดและนโยบายความเป็นส่วนตัวก่อน" });
  const client = await pool.connect();
  try {
    await client.query("BEGIN");
    const r = await client.query("SELECT crm_register_member($1,$2,$3,$4) AS id",
      [phone, String(b.full_name || "").trim() || null, req.user.id, b.customer_id || null]);
    const id = r.rows[0].id;
    const sets = []; const args = [id];
    for (const f of PROFILE_FIELDS) if (f !== "full_name" && b[f] !== undefined && b[f] !== "") { args.push(b[f]); sets.push(`${f} = $${args.length}`); }
    args.push(!!b.marketing_consent); sets.push(`marketing_consent = $${args.length}`);
    await client.query(`UPDATE customers SET ${sets.join(", ")} WHERE id = $1`, args);
    const v = await client.query("SELECT version FROM crm_consent_versions WHERE is_current LIMIT 1");
    const ver = v.rows[0] ? v.rows[0].version : null;
    await client.query(`INSERT INTO crm_consents (customer_id, kind, granted, version, channel, recorded_by)
                        VALUES ($1,'terms',true,$2,'staff',$3), ($1,'marketing',$4,$2,'staff',$3)`, [id, ver, req.user.id, !!b.marketing_consent]);
    await client.query("COMMIT");
    req.params.id = id;
    return getMember(req, res.status(201));
  } catch (err) { await client.query("ROLLBACK").catch(() => {}); fail(res, err, "สมัครสมาชิกไม่สำเร็จ"); }
  finally { client.release(); }
}

// PATCH /api/crm/members/:id   (แก้โปรไฟล์ — แก้แต้ม/ระดับทางนี้ไม่ได้)
async function updateMember(req, res) {
  const b = req.body || {}; const sets = []; const args = [req.params.id];
  for (const f of PROFILE_FIELDS) if (b[f] !== undefined) { args.push(b[f] === "" ? null : b[f]); sets.push(`${f} = $${args.length}`); }
  if (b.full_name !== undefined && !String(b.full_name).trim()) return res.status(400).json({ error: "ชื่อห้ามว่าง" });
  try {
    if (sets.length) {
      const r = await pool.query(`UPDATE customers SET ${sets.join(", ")} WHERE id = $1 AND is_member`, args);
      if (!r.rowCount) return res.status(404).json({ error: "ไม่พบสมาชิก" });
    }
    if (b.marketing_consent !== undefined) {
      await pool.query("UPDATE customers SET marketing_consent = $2 WHERE id = $1 AND is_member", [req.params.id, !!b.marketing_consent]);
      await pool.query(`INSERT INTO crm_consents (customer_id, kind, granted, channel, recorded_by) VALUES ($1,'marketing',$2,'staff',$3)`,
        [req.params.id, !!b.marketing_consent, req.user.id]);
    }
    await pool.query(`INSERT INTO crm_audit_log (user_id, action, entity, entity_id, detail) VALUES ($1,'member.update','customer',$2,$3)`,
      [req.user.id, req.params.id, JSON.stringify({ fields: Object.keys(b) })]);
    return getMember(req, res);
  } catch (err) { fail(res, err, "บันทึกข้อมูลสมาชิกไม่สำเร็จ"); }
}

// PATCH /api/crm/members/:id/status   body: { status: 'active' | 'suspended' }   (แอดมิน)
async function setMemberStatus(req, res) {
  const status = (req.body || {}).status;
  if (!["active", "suspended"].includes(status)) return res.status(400).json({ error: "สถานะไม่ถูกต้อง" });
  try {
    const r = await pool.query("UPDATE customers SET member_status = $2 WHERE id = $1 AND is_member", [req.params.id, status]);
    if (!r.rowCount) return res.status(404).json({ error: "ไม่พบสมาชิก" });
    await pool.query(`INSERT INTO crm_audit_log (user_id, action, entity, entity_id, detail) VALUES ($1,'member.status','customer',$2,$3)`,
      [req.user.id, req.params.id, JSON.stringify({ status })]);
    res.json({ ok: true, status });
  } catch (err) { fail(res, err, "เปลี่ยนสถานะไม่สำเร็จ"); }
}

// ── แต้ม ───────────────────────────────────────────────────────

// POST /api/crm/members/:id/earn   body: { sale_id } หรือ { amount, receipt_ref, note }
//   amount = ยอดก่อน VAT หลังหักส่วนลด · ถ้าส่ง sale_id ฐานข้อมูลจะอ่านยอดจากบิลเอง (ปลอดภัยกว่า)
async function earnPoints(req, res) {
  const b = req.body || {};
  try {
    let row;
    if (b.sale_id) {
      const s = await pool.query("SELECT customer_id FROM sales WHERE id = $1", [b.sale_id]);
      if (!s.rows[0]) return res.status(404).json({ error: "ไม่พบบิล" });
      if (s.rows[0].customer_id !== req.params.id) return res.status(400).json({ error: "บิลนี้ไม่ใช่ของสมาชิกคนนี้" });
      row = (await pool.query("SELECT * FROM crm_earn_from_sale($1,$2)", [b.sale_id, req.user.id])).rows[0];
    } else {
      const amount = Number(b.amount);
      if (!Number.isFinite(amount) || amount <= 0) return res.status(400).json({ error: "กรุณากรอกยอดใช้จ่ายให้ถูกต้อง" });
      if (amount > 50000000) return res.status(400).json({ error: "ยอดสูงผิดปกติ กรุณาตรวจสอบ" });
      row = (await pool.query("SELECT * FROM crm_earn_points($1,$2,$3,NULL,$4,$5)",
        [req.params.id, amount, req.user.id, b.receipt_ref || null, b.note || null])).rows[0];
    }
    res.status(201).json({ ledger_id: row.id, points: row.points, carry_after: Number(row.carry_after), amount: Number(row.amount_baht) });
  } catch (err) { fail(res, err, "ให้แต้มไม่สำเร็จ"); }
}

// POST /api/crm/members/:id/adjust   body: { points, reason, type?: 'adjust'|'bonus'|'welcome' }   (แอดมิน/พนักงาน — ต้องมีเหตุผล บันทึกว่าใครทำ)
async function adjustPoints(req, res) {
  const b = req.body || {}; const points = toInt(b.points, 0);
  const type = ["adjust", "bonus", "welcome"].includes(b.type) ? b.type : "adjust";
  try {
    const row = (await pool.query("SELECT * FROM crm_adjust_points($1,$2,$3,$4,$5)", [req.params.id, points, req.user.id, b.reason || "", type])).rows[0];
    res.status(201).json({ ledger_id: row.id, points: row.points });
  } catch (err) { fail(res, err, "ปรับแต้มไม่สำเร็จ"); }
}

// POST /api/crm/ledger/:id/cancel   body: { reason }   (แอดมิน)
async function cancelLedger(req, res) {
  try {
    const row = (await pool.query("SELECT * FROM crm_cancel_earn($1,$2,$3)", [toInt(req.params.id, 0), req.user.id, (req.body || {}).reason || ""])).rows[0];
    res.status(201).json({ ledger_id: row.id, points: row.points });
  } catch (err) { fail(res, err, "ยกเลิกรายการไม่สำเร็จ"); }
}

// ── สิทธิพิเศษ ─────────────────────────────────────────────────

const REWARD_FIELDS = ["kind", "name_th", "name_en", "detail", "category", "image_url", "points_cost", "discount_kind", "discount_value",
  "max_discount", "min_spend", "stock_left", "per_member_limit", "min_tier_level", "staff_can_issue", "member_can_issue",
  "starts_at", "ends_at", "valid_days", "is_active", "sort_order",
  // เพิ่มใน 002 — จำกัดการซื้อ/การใช้แบบ ChocoCRM
  "detail_en", "face_value", "buy_limit_total", "buy_limit_year", "buy_limit_month", "buy_limit_day",
  "buy_member_year", "buy_member_month", "buy_member_day", "use_starts_at", "use_ends_at",
  "use_limit_total", "use_limit_year", "use_limit_month", "use_limit_day",
  "use_member_total", "use_member_year", "use_member_month", "use_member_day"];

// GET /api/crm/rewards?all=1   (ค่าเริ่มต้น: เฉพาะที่เปิดใช้และอยู่ในช่วงเวลา)
async function listRewards(req, res) {
  try {
    const all = req.query.all === "1" && req.user.role === "admin";
    const { rows } = await pool.query(
      `SELECT * FROM crm_rewards ${all ? "" : "WHERE is_active AND starts_at <= now() AND (ends_at IS NULL OR ends_at > now())"}
       ORDER BY sort_order, id`);
    res.json(rows);
  } catch (err) { fail(res, err, "ไม่สามารถโหลดสิทธิพิเศษได้"); }
}

function rewardCheck(b, partial) {
  if (!partial || b.name_th !== undefined) if (!String(b.name_th || "").trim()) return "กรุณากรอกชื่อสิทธิพิเศษ";
  if (!partial || b.kind !== undefined) if (!["reward", "coupon", "smartcode"].includes(b.kind)) return "ประเภทไม่ถูกต้อง";
  if (b.discount_kind === "percent" && (b.max_discount === undefined || b.max_discount === null || b.max_discount === "")) return "ส่วนลดแบบ % ต้องกำหนดลดสูงสุด";
  if (b.discount_kind === "percent" && !(Number(b.discount_value) > 0 && Number(b.discount_value) <= 100)) return "เปอร์เซ็นต์ส่วนลดต้องอยู่ระหว่าง 1–100";
  if (b.points_cost !== undefined && !(toInt(b.points_cost, -1) >= 0)) return "จำนวนแต้มต้องไม่ติดลบ";
  return null;
}

// POST /api/crm/rewards   (แอดมิน)
async function createReward(req, res) {
  const b = req.body || {}; const bad = rewardCheck(b, false);
  if (bad) return res.status(400).json({ error: bad });
  const cols = REWARD_FIELDS.filter((f) => b[f] !== undefined && b[f] !== "");
  try {
    const { rows } = await pool.query(
      `INSERT INTO crm_rewards (${cols.join(", ")}, created_by) VALUES (${cols.map((_, i) => `$${i + 1}`).join(", ")}, $${cols.length + 1}) RETURNING *`,
      [...cols.map((f) => b[f]), req.user.id]);
    await pool.query(`INSERT INTO crm_audit_log (user_id, action, entity, entity_id) VALUES ($1,'reward.create','reward',$2)`, [req.user.id, String(rows[0].id)]);
    res.status(201).json(rows[0]);
  } catch (err) { fail(res, err, "สร้างสิทธิพิเศษไม่สำเร็จ"); }
}

// PATCH /api/crm/rewards/:id   (แอดมิน)
async function updateReward(req, res) {
  const b = req.body || {}; const bad = rewardCheck(b, true);
  if (bad) return res.status(400).json({ error: bad });
  const cols = REWARD_FIELDS.filter((f) => b[f] !== undefined);
  if (!cols.length) return res.status(400).json({ error: "ไม่มีข้อมูลให้แก้ไข" });
  try {
    const { rows } = await pool.query(
      `UPDATE crm_rewards SET ${cols.map((f, i) => `${f} = $${i + 2}`).join(", ")}, updated_at = now() WHERE id = $1 RETURNING *`,
      [toInt(req.params.id, 0), ...cols.map((f) => (b[f] === "" ? null : b[f]))]);
    if (!rows[0]) return res.status(404).json({ error: "ไม่พบสิทธิพิเศษ" });
    await pool.query(`INSERT INTO crm_audit_log (user_id, action, entity, entity_id, detail) VALUES ($1,'reward.update','reward',$2,$3)`,
      [req.user.id, String(rows[0].id), JSON.stringify({ fields: cols })]);
    res.json(rows[0]);
  } catch (err) { fail(res, err, "แก้ไขสิทธิพิเศษไม่สำเร็จ"); }
}

// POST /api/crm/members/:id/redeem   body: { reward_id }
async function redeemReward(req, res) {
  try {
    const row = (await pool.query("SELECT * FROM crm_issue_reward($1,$2,$3,'staff')", [req.params.id, toInt((req.body || {}).reward_id, 0), req.user.id])).rows[0];
    res.status(201).json(row);
  } catch (err) { fail(res, err, "แลกสิทธิ์ไม่สำเร็จ"); }
}

// POST /api/crm/redemptions/use   body: { code, sale_id? }
async function useRedemption(req, res) {
  const b = req.body || {};
  if (!String(b.code || "").trim()) return res.status(400).json({ error: "กรุณากรอกหรือสแกนโค้ด" });
  try {
    const row = (await pool.query("SELECT * FROM crm_use_redemption($1,$2,$3)", [String(b.code).trim().toUpperCase(), req.user.id, b.sale_id || null])).rows[0];
    res.json(row);
  } catch (err) { fail(res, err, "ใช้สิทธิ์ไม่สำเร็จ"); }
}

// POST /api/crm/redemptions/:id/cancel
async function cancelRedemption(req, res) {
  try {
    const row = (await pool.query("SELECT * FROM crm_cancel_redemption($1,$2)", [toInt(req.params.id, 0), req.user.id])).rows[0];
    res.json(row);
  } catch (err) { fail(res, err, "ยกเลิกสิทธิ์ไม่สำเร็จ"); }
}

// ── Wishlist ───────────────────────────────────────────────────
async function addWish(req, res) {
  const b = req.body || {};
  if (!String(b.title || "").trim()) return res.status(400).json({ error: "กรุณากรอกชื่อรายการ" });
  try {
    const { rows } = await pool.query(
      `INSERT INTO crm_wishlist (customer_id, product_id, title, note, created_by)
       SELECT id, $2, $3, $4, $5 FROM customers WHERE id = $1 AND is_member RETURNING *`,
      [req.params.id, b.product_id || null, String(b.title).trim(), b.note || null, req.user.id]);
    if (!rows[0]) return res.status(404).json({ error: "ไม่พบสมาชิก" });
    res.status(201).json(rows[0]);
  } catch (err) { fail(res, err, "เพิ่ม Wishlist ไม่สำเร็จ"); }
}
async function removeWish(req, res) {
  try {
    const r = await pool.query("DELETE FROM crm_wishlist WHERE id = $1 AND customer_id = $2", [toInt(req.params.wishId, 0), req.params.id]);
    if (!r.rowCount) return res.status(404).json({ error: "ไม่พบรายการ" });
    res.json({ ok: true });
  } catch (err) { fail(res, err, "ลบ Wishlist ไม่สำเร็จ"); }
}

// ── ตั้งค่า: ระดับ / กติกาแต้ม ──────────────────────────────────
async function listTiers(req, res) {
  try {
    const { rows } = await pool.query(
      `SELECT t.*, (SELECT count(*)::int FROM customers c WHERE c.crm_tier_id = t.id AND c.is_member) AS members,
              COALESCE((SELECT json_agg(json_build_object('reward_id', tr.reward_id, 'name_th', w.name_th, 'qty', tr.qty, 'valid_days', tr.valid_days) ORDER BY tr.id)
                        FROM crm_tier_rewards tr JOIN crm_rewards w ON w.id = tr.reward_id WHERE tr.tier_id = t.id), '[]') AS rewards
       FROM crm_tiers t ORDER BY level`);
    res.json(rows);
  } catch (err) { fail(res, err, "ไม่สามารถโหลดระดับสมาชิกได้"); }
}

const TIER_FIELDS = ["name_th", "name_en", "detail", "icon_url", "card_image_url", "point_multiplier", "tagline_th", "benefits",
  "card_color", "foil_color", "is_active", "valid_days", "up_spend", "up_window_days", "keep_spend", "keep_window_days",
  "keep_max_times", "down_to_level"];
const TIER_NUMS = ["valid_days", "up_spend", "up_window_days", "keep_spend", "keep_window_days", "keep_max_times", "down_to_level"];

// PATCH /api/crm/tiers/:id   (แอดมิน)  — เงื่อนไข ขึ้นระดับ / รักษาระดับ / ลดระดับ แบบ ChocoCRM
async function updateTier(req, res) {
  const b = req.body || {};
  const cols = TIER_FIELDS.filter((f) => b[f] !== undefined);
  if (!cols.length) return res.status(400).json({ error: "ไม่มีข้อมูลให้แก้ไข" });
  for (const f of TIER_NUMS) if (b[f] !== undefined && b[f] !== null && b[f] !== "" && !(Number(b[f]) >= 0)) return res.status(400).json({ error: "ตัวเลขเงื่อนไขระดับต้องไม่ติดลบ" });
  const client = await pool.connect();
  try {
    await client.query("BEGIN");
    const { rows } = await client.query(`UPDATE crm_tiers SET ${cols.map((f, i) => `${f} = $${i + 2}`).join(", ")} WHERE id = $1 RETURNING *`,
      [toInt(req.params.id, 0), ...cols.map((f) => (b[f] === "" ? null : b[f]))]);
    if (!rows[0]) { await client.query("ROLLBACK"); return res.status(404).json({ error: "ไม่พบระดับสมาชิก" }); }
    const t = rows[0];
    if (t.down_to_level !== null && t.down_to_level >= t.level) { await client.query("ROLLBACK"); return res.status(400).json({ error: "ระดับที่จะลดไปต้องต่ำกว่าระดับนี้" }); }
    if (t.keep_spend !== null && t.valid_days === null) { await client.query("ROLLBACK"); return res.status(400).json({ error: "ตั้งเกณฑ์รักษาระดับได้เมื่อระดับมีวันหมดอายุ" }); }
    await client.query(`INSERT INTO crm_audit_log (user_id, action, entity, entity_id, detail) VALUES ($1,'tier.update','tier',$2,$3)`,
      [req.user.id, String(t.id), JSON.stringify(b)]);
    await client.query("COMMIT");
    res.json(t);
  } catch (err) { await client.query("ROLLBACK").catch(() => {}); fail(res, err, "แก้ไขระดับสมาชิกไม่สำเร็จ"); }
  finally { client.release(); }
}

// PUT /api/crm/tiers/:id/rewards   (แอดมิน)  body: { items: [{ reward_id, qty, valid_days }] } — สิทธิ์ที่แจกเมื่อขึ้นระดับ (แทนที่ทั้งชุด)
async function setTierRewards(req, res) {
  const items = Array.isArray((req.body || {}).items) ? req.body.items : null;
  if (!items) return res.status(400).json({ error: "กรุณาส่งรายการสิทธิพิเศษ" });
  for (const it of items) if (!(toInt(it.reward_id, 0) > 0) || !(toInt(it.qty, 0) > 0)) return res.status(400).json({ error: "รายการสิทธิพิเศษหรือจำนวนไม่ถูกต้อง" });
  const tid = toInt(req.params.id, 0); const client = await pool.connect();
  try {
    await client.query("BEGIN");
    if (!(await client.query("SELECT 1 FROM crm_tiers WHERE id = $1", [tid])).rowCount) { await client.query("ROLLBACK"); return res.status(404).json({ error: "ไม่พบระดับสมาชิก" }); }
    await client.query("DELETE FROM crm_tier_rewards WHERE tier_id = $1", [tid]);
    for (const it of items)
      await client.query("INSERT INTO crm_tier_rewards (tier_id, reward_id, qty, valid_days) VALUES ($1,$2,$3,$4)",
        [tid, toInt(it.reward_id, 0), toInt(it.qty, 1), it.valid_days === null || it.valid_days === "" ? null : toInt(it.valid_days, 365)]);
    await client.query(`INSERT INTO crm_audit_log (user_id, action, entity, entity_id, detail) VALUES ($1,'tier.rewards','tier',$2,$3)`,
      [req.user.id, String(tid), JSON.stringify(items)]);
    await client.query("COMMIT");
    res.json({ ok: true, count: items.length });
  } catch (err) { await client.query("ROLLBACK").catch(() => {}); fail(res, err, "บันทึกสิทธิ์ของระดับไม่สำเร็จ"); }
  finally { client.release(); }
}

// POST /api/crm/tiers/maintenance   (แอดมิน) — ตรวจคนที่ครบอายุระดับ: รักษา หรือ ลดระดับ (ควรตั้งให้รันวันละครั้ง)
async function runTierMaintenance(req, res) {
  try { res.json({ checked: (await pool.query("SELECT crm_run_tier_maintenance() AS n")).rows[0].n }); }
  catch (err) { fail(res, err, "ตรวจระดับสมาชิกไม่สำเร็จ"); }
}

async function getRule(req, res) {
  try {
    const { rows } = await pool.query(
      `SELECT * FROM crm_point_rules WHERE is_active AND starts_at <= now() AND (ends_at IS NULL OR ends_at > now()) ORDER BY starts_at DESC LIMIT 1`);
    res.json(rows[0] || null);
  } catch (err) { fail(res, err, "ไม่สามารถโหลดกติกาแต้มได้"); }
}

// POST /api/crm/rules   (แอดมิน) — ไม่แก้กติกาเดิม ปิดของเก่าแล้วเพิ่มแถวใหม่ จะได้ย้อนดูได้ว่าช่วงไหนใช้กติกาอะไร
async function setRule(req, res) {
  const b = req.body || {}; const baht = Number(b.baht_per_unit); const pts = toInt(b.points_per_unit, 0);
  if (!(baht > 0) || !(pts > 0)) return res.status(400).json({ error: "ยอดเงินและแต้มต้องมากกว่า 0" });
  const client = await pool.connect();
  try {
    await client.query("BEGIN");
    await client.query("UPDATE crm_point_rules SET is_active = FALSE, ends_at = now() WHERE is_active");
    const { rows } = await client.query(
      `INSERT INTO crm_point_rules (name, baht_per_unit, points_per_unit, carry_remainder, expiry_months, created_by) VALUES ($1,$2,$3,$4,$5,$6) RETURNING *`,
      [b.name || `${baht} บาท = ${pts} แต้ม`, baht, pts, b.carry_remainder === true, b.expiry_months || null, req.user.id]);
    await client.query(`INSERT INTO crm_audit_log (user_id, action, entity, entity_id, detail) VALUES ($1,'rule.set','rule',$2,$3)`,
      [req.user.id, String(rows[0].id), JSON.stringify(b)]);
    await client.query("COMMIT");
    res.status(201).json(rows[0]);
  } catch (err) { await client.query("ROLLBACK").catch(() => {}); fail(res, err, "บันทึกกติกาแต้มไม่สำเร็จ"); }
  finally { client.release(); }
}

// ── แต้มต้อนรับ ─────────────────────────────────────────────────
async function getWelcome(req, res) {
  try { res.json((await pool.query("SELECT * FROM crm_welcome_rules ORDER BY is_active DESC, id DESC LIMIT 1")).rows[0] || null); }
  catch (err) { fail(res, err, "ไม่สามารถโหลดกิจกรรมต้อนรับได้"); }
}

// POST /api/crm/welcome   (แอดมิน)  body: { name, points, is_active } — ปิดของเก่าแล้วเพิ่มแถวใหม่
async function setWelcome(req, res) {
  const b = req.body || {}; const pts = toInt(b.points, 0);
  if (!(pts > 0)) return res.status(400).json({ error: "แต้มต้อนรับต้องมากกว่า 0" });
  const client = await pool.connect();
  try {
    await client.query("BEGIN");
    await client.query("UPDATE crm_welcome_rules SET is_active = FALSE, ends_at = now() WHERE is_active");
    const { rows } = await client.query("INSERT INTO crm_welcome_rules (name, points, is_active, created_by) VALUES ($1,$2,$3,$4) RETURNING *",
      [String(b.name || `Welcome ${pts} Point`).trim(), pts, b.is_active !== false, req.user.id]);
    await client.query(`INSERT INTO crm_audit_log (user_id, action, entity, entity_id, detail) VALUES ($1,'welcome.set','welcome',$2,$3)`,
      [req.user.id, String(rows[0].id), JSON.stringify(b)]);
    await client.query("COMMIT");
    res.status(201).json(rows[0]);
  } catch (err) { await client.query("ROLLBACK").catch(() => {}); fail(res, err, "บันทึกกิจกรรมต้อนรับไม่สำเร็จ"); }
  finally { client.release(); }
}

// ── แพ็กเกจ ─────────────────────────────────────────────────────
const PKG_FIELDS = ["name_th", "name_en", "detail", "image_url", "points_cost", "price_baht", "valid_days", "open_limit_member",
  "starts_at", "ends_at", "is_active"];
const PKG_SELECT = `SELECT k.*, COALESCE((SELECT json_agg(json_build_object('reward_id', i.reward_id, 'name_th', w.name_th, 'qty', i.qty) ORDER BY i.id)
    FROM crm_package_items i JOIN crm_rewards w ON w.id = i.reward_id WHERE i.package_id = k.id), '[]') AS items FROM crm_packages k`;

// GET /api/crm/packages?all=1
async function listPackages(req, res) {
  try {
    const all = req.query.all === "1" && req.user.role === "admin";
    res.json((await pool.query(`${PKG_SELECT} ${all ? "" : "WHERE k.is_active AND k.starts_at <= now() AND (k.ends_at IS NULL OR k.ends_at > now())"} ORDER BY k.id`)).rows);
  } catch (err) { fail(res, err, "ไม่สามารถโหลดแพ็กเกจได้"); }
}

function pkgItems(b) {
  if (b.items === undefined) return { items: null };
  if (!Array.isArray(b.items) || !b.items.length) return { error: "แพ็กเกจต้องมีสิทธิพิเศษอย่างน้อย 1 รายการ" };
  for (const it of b.items) if (!(toInt(it.reward_id, 0) > 0) || !(toInt(it.qty, 0) > 0)) return { error: "รายการสิทธิพิเศษหรือจำนวนไม่ถูกต้อง" };
  return { items: b.items };
}

// POST /api/crm/packages   (แอดมิน)  body: { name_th, ..., items: [{ reward_id, qty }] }
// PATCH /api/crm/packages/:id   (แอดมิน)
async function savePackage(req, res) {
  const b = req.body || {}; const id = req.params.id ? toInt(req.params.id, 0) : null;
  if (!id && !String(b.name_th || "").trim()) return res.status(400).json({ error: "กรุณากรอกชื่อแพ็กเกจ" });
  if (b.points_cost !== undefined && !(toInt(b.points_cost, -1) >= 0)) return res.status(400).json({ error: "จำนวนแต้มต้องไม่ติดลบ" });
  const pi = pkgItems(b); if (pi.error) return res.status(400).json({ error: pi.error });
  if (!id && !pi.items) return res.status(400).json({ error: "แพ็กเกจต้องมีสิทธิพิเศษอย่างน้อย 1 รายการ" });
  const cols = PKG_FIELDS.filter((f) => b[f] !== undefined && (id || b[f] !== ""));
  const client = await pool.connect();
  try {
    await client.query("BEGIN");
    let pid = id;
    if (!id) {
      pid = (await client.query(
        `INSERT INTO crm_packages (${cols.join(", ")}, created_by) VALUES (${cols.map((_, i) => `$${i + 1}`).join(", ")}, $${cols.length + 1}) RETURNING id`,
        [...cols.map((f) => b[f]), req.user.id])).rows[0].id;
    } else {
      const u = await client.query(`UPDATE crm_packages SET ${cols.map((f, i) => `${f} = $${i + 2}, `).join("")}updated_at = now() WHERE id = $1 RETURNING id`,
        [id, ...cols.map((f) => (b[f] === "" ? null : b[f]))]);
      if (!u.rowCount) { await client.query("ROLLBACK"); return res.status(404).json({ error: "ไม่พบแพ็กเกจ" }); }
    }
    if (pi.items) {
      await client.query("DELETE FROM crm_package_items WHERE package_id = $1", [pid]);
      for (const it of pi.items) await client.query("INSERT INTO crm_package_items (package_id, reward_id, qty) VALUES ($1,$2,$3)", [pid, toInt(it.reward_id, 0), toInt(it.qty, 1)]);
    }
    await client.query(`INSERT INTO crm_audit_log (user_id, action, entity, entity_id) VALUES ($1,$2,'package',$3)`, [req.user.id, id ? "package.update" : "package.create", String(pid)]);
    await client.query("COMMIT");
    res.status(id ? 200 : 201).json((await pool.query(`${PKG_SELECT} WHERE k.id = $1`, [pid])).rows[0]);
  } catch (err) { await client.query("ROLLBACK").catch(() => {}); fail(res, err, "บันทึกแพ็กเกจไม่สำเร็จ"); }
  finally { client.release(); }
}

// POST /api/crm/members/:id/packages   body: { package_id } — เปิดแพ็กเกจให้สมาชิก
async function openPackage(req, res) {
  try {
    const mp = (await pool.query("SELECT * FROM crm_open_package($1,$2,$3)", [req.params.id, toInt((req.body || {}).package_id, 0), req.user.id])).rows[0];
    const reds = await pool.query(`SELECT r.id, r.code, r.qty_total, r.qty_used, w.name_th FROM crm_redemptions r JOIN crm_rewards w ON w.id = r.reward_id WHERE r.member_package_id = $1`, [mp.id]);
    res.status(201).json({ ...mp, redemptions: reds.rows });
  } catch (err) { fail(res, err, "เปิดแพ็กเกจไม่สำเร็จ"); }
}

// ── QR Code สะสมแต้ม ────────────────────────────────────────────
// POST /api/crm/qr   body: { kind: 'earn'|'bonus', amount?, points?, receipt_ref?, note?, expires_at? }
async function createQr(req, res) {
  const b = req.body || {};
  if (b.receipt_ref && String(b.receipt_ref).length > 50) return res.status(400).json({ error: "เลขที่อ้างอิงใบเสร็จยาวได้ไม่เกิน 50 ตัวอักษร" });
  try {
    const q = (await pool.query("SELECT * FROM crm_create_qr($1,$2,$3,$4,$5,$6,$7)",
      [b.kind, b.amount === undefined || b.amount === "" ? null : Number(b.amount), b.points === undefined || b.points === "" ? null : toInt(b.points, 0),
       b.receipt_ref || null, b.note || null, b.expires_at || null, req.user.id])).rows[0];
    res.status(201).json(q);
  } catch (err) { fail(res, err, "สร้าง QR Code ไม่สำเร็จ"); }
}

// GET /api/crm/qr?limit=   — ประวัติการทำรายการ
async function listQr(req, res) {
  try {
    const { rows } = await pool.query(
      `SELECT q.*, u.full_name AS by_name, c.full_name AS claimed_name, c.phone AS claimed_phone,
              CASE WHEN q.status = 'open' AND q.expires_at <= now() THEN 'expired' ELSE q.status END AS show_status
       FROM crm_qr_codes q LEFT JOIN users u ON u.id = q.created_by LEFT JOIN customers c ON c.id = q.claimed_by
       ORDER BY q.id DESC LIMIT $1`, [Math.min(Math.max(toInt(req.query.limit, 50), 1), 200)]);
    res.json(rows);
  } catch (err) { fail(res, err, "ไม่สามารถโหลดประวัติ QR ได้"); }
}

// POST /api/crm/qr/claim   body: { code, member_id } — รับแต้มจาก QR (ตอนนี้พนักงานกดแทนลูกค้า · เว็บลูกค้าจะเรียกทางเดียวกันในเฟส 2)
async function claimQr(req, res) {
  const b = req.body || {};
  if (!String(b.code || "").trim() || !b.member_id) return res.status(400).json({ error: "กรุณาระบุโค้ดและสมาชิก" });
  try {
    const l = (await pool.query("SELECT * FROM crm_claim_qr($1,$2)", [String(b.code).trim().toUpperCase(), b.member_id])).rows[0];
    res.status(201).json({ ledger_id: l.id, type: l.type, points: l.points, amount: l.amount_baht === null ? null : Number(l.amount_baht) });
  } catch (err) { fail(res, err, "รับแต้มจาก QR ไม่สำเร็จ"); }
}

// POST /api/crm/qr/:id/cancel
async function cancelQr(req, res) {
  try {
    const { rows } = await pool.query("UPDATE crm_qr_codes SET status = 'cancelled' WHERE id = $1 AND status = 'open' RETURNING *", [toInt(req.params.id, 0)]);
    if (!rows[0]) return res.status(400).json({ error: "ยกเลิกได้เฉพาะ QR ที่ยังไม่ถูกใช้" });
    await pool.query(`INSERT INTO crm_audit_log (user_id, action, entity, entity_id) VALUES ($1,'qr.cancel','qr',$2)`, [req.user.id, String(rows[0].id)]);
    res.json(rows[0]);
  } catch (err) { fail(res, err, "ยกเลิก QR ไม่สำเร็จ"); }
}

// เทมเพลต QR : GET /qr/templates · POST /qr/templates · DELETE /qr/templates/:id
async function listQrTemplates(req, res) {
  try { res.json((await pool.query("SELECT * FROM crm_qr_templates ORDER BY id DESC")).rows); }
  catch (err) { fail(res, err, "ไม่สามารถโหลดเทมเพลตได้"); }
}
async function createQrTemplate(req, res) {
  const b = req.body || {};
  if (!String(b.name || "").trim()) return res.status(400).json({ error: "กรุณากรอกชื่อเทมเพลต" });
  if (!["earn", "bonus"].includes(b.kind)) return res.status(400).json({ error: "ประเภท QR ไม่ถูกต้อง" });
  try {
    const { rows } = await pool.query("INSERT INTO crm_qr_templates (name, kind, amount_baht, points, note, created_by) VALUES ($1,$2,$3,$4,$5,$6) RETURNING *",
      [String(b.name).trim(), b.kind, b.amount ? Number(b.amount) : null, b.points ? toInt(b.points, 0) : null, b.note || null, req.user.id]);
    res.status(201).json(rows[0]);
  } catch (err) { fail(res, err, "บันทึกเทมเพลตไม่สำเร็จ"); }
}
async function deleteQrTemplate(req, res) {
  try {
    const r = await pool.query("DELETE FROM crm_qr_templates WHERE id = $1", [toInt(req.params.id, 0)]);
    res.status(r.rowCount ? 200 : 404).json(r.rowCount ? { ok: true } : { error: "ไม่พบเทมเพลต" });
  } catch (err) { fail(res, err, "ลบเทมเพลตไม่สำเร็จ"); }
}

// ── กิจกรรมของสมาชิก (แต้ม / สิทธิพิเศษ / แพ็กเกจ รวมในรายการเดียว) ─────
// GET /api/crm/members/:id/activity?type=points|rewards|packages&days=30
async function memberActivity(req, res) {
  const id = req.params.id; const type = String(req.query.type || ""); const days = Math.min(Math.max(toInt(req.query.days, 30), 1), 3650);
  const parts = [];
  if (!type || type === "points") parts.push(`SELECT 'points' AS grp, l.type AS action, COALESCE(l.reason, l.receipt_ref) AS title, l.points, 1 AS qty, l.created_at AS at
      FROM crm_point_ledger l WHERE l.customer_id = $1 AND l.type NOT IN ('redeem','refund','package')`);
  if (!type || type === "rewards") parts.push(`SELECT 'rewards' AS grp, CASE WHEN r.status = 'cancelled' THEN 'cancel' ELSE 'issue' END AS action, w.name_th AS title, -r.points_spent AS points, r.qty_total AS qty, r.issued_at AS at
      FROM crm_redemptions r JOIN crm_rewards w ON w.id = r.reward_id WHERE r.customer_id = $1 AND r.source <> 'package'
    UNION ALL SELECT 'rewards', 'use', w.name_th, 0, 1, u.used_at FROM crm_redemption_uses u JOIN crm_rewards w ON w.id = u.reward_id WHERE u.customer_id = $1`);
  if (!type || type === "packages") parts.push(`SELECT 'packages' AS grp, 'open' AS action, k.name_th AS title, -mp.points_spent AS points, 1 AS qty, mp.opened_at AS at
      FROM crm_member_packages mp JOIN crm_packages k ON k.id = mp.package_id WHERE mp.customer_id = $1`);
  if (!parts.length) return res.status(400).json({ error: "ประเภทกิจกรรมไม่ถูกต้อง" });
  try {
    const { rows } = await pool.query(`SELECT * FROM (${parts.join(" UNION ALL ")}) x WHERE at >= now() - make_interval(days => $2) ORDER BY at DESC LIMIT 200`, [id, days]);
    res.json(rows);
  } catch (err) { fail(res, err, "ไม่สามารถโหลดกิจกรรมได้"); }
}

// GET /api/crm/consent — ประกาศความเป็นส่วนตัวฉบับปัจจุบัน (หน้าสมัครสมาชิกเปิดให้ลูกค้าอ่านก่อนยอมรับ)
async function currentConsent(req, res) {
  try {
    const { rows } = await pool.query(
      `SELECT version, title, content_th, content_en, company_name, contact_phone, contact_email, business_hours, channels, effective_from
       FROM crm_consent_versions WHERE is_current LIMIT 1`);
    res.json(rows[0] || null);
  } catch (err) { fail(res, err, "ไม่สามารถโหลดประกาศความเป็นส่วนตัวได้"); }
}

// ── ภาพรวม / ประวัติการใช้งาน ───────────────────────────────────
// GET /api/crm/dashboard?days=30
async function dashboard(req, res) {
  const days = Math.min(Math.max(toInt(req.query.days, 30), 1), 366);
  try {
    const q = await pool.query(
      `SELECT (SELECT count(*)::int FROM customers WHERE is_member) AS members,
              (SELECT count(*)::int FROM customers WHERE is_member AND member_since >= now() - make_interval(days => $1)) AS new_members,
              (SELECT count(*)::int FROM customers WHERE is_member AND line_user_id IS NOT NULL) AS line_linked,
              (SELECT count(*)::int FROM customers WHERE is_member AND marketing_consent) AS marketing_ok,
              (SELECT COALESCE(sum(points),0)::int FROM crm_point_ledger WHERE points > 0 AND created_at >= now() - make_interval(days => $1)) AS points_given,
              (SELECT COALESCE(-sum(points),0)::int FROM crm_point_ledger WHERE type = 'redeem' AND created_at >= now() - make_interval(days => $1)) AS points_redeemed,
              (SELECT count(*)::int FROM crm_point_ledger WHERE type = 'earn' AND created_at >= now() - make_interval(days => $1)) AS earn_count,
              (SELECT COALESCE(sum(crm_points_earned - crm_points_used),0)::int FROM customers WHERE is_member) AS points_outstanding,
              (SELECT COALESCE(sum(amount_baht),0)::float FROM crm_point_ledger WHERE type = 'earn' AND created_at >= now() - make_interval(days => $1)) AS earn_amount,
              (SELECT count(*)::int FROM crm_point_ledger WHERE type = 'redeem' AND created_at >= now() - make_interval(days => $1)) AS redeem_count,
              (SELECT count(*)::int FROM customers WHERE is_member AND gender = 'female') AS gender_female,
              (SELECT count(*)::int FROM customers WHERE is_member AND gender = 'male') AS gender_male,
              (SELECT count(DISTINCT s.customer_id)::int FROM crm_consents s JOIN customers c ON c.id = s.customer_id AND c.is_member WHERE s.kind = 'terms' AND s.granted) AS terms_ok`, [days]);
    // แต้มที่แจกย้อนหลัง 4 ช่วง ช่วงละ 7 วัน (ช่วงสุดท้ายจบวันนี้) — ใช้วาดกราฟในหน้าภาพรวม
    const weekly = await pool.query(
      `SELECT to_char(w.s AT TIME ZONE 'Asia/Bangkok', 'YYYY-MM-DD') AS week_start,
              COALESCE((SELECT sum(l.points) FROM crm_point_ledger l WHERE l.points > 0 AND l.created_at >= w.s AND l.created_at < w.s + interval '7 days'), 0)::int AS points
       FROM generate_series(date_trunc('day', now()) - interval '27 days', date_trunc('day', now()) - interval '6 days', interval '7 days') AS w(s) ORDER BY w.s`);
    const tiers = await pool.query(
      `SELECT t.level, t.name_th, count(c.id)::int AS members FROM crm_tiers t LEFT JOIN customers c ON c.crm_tier_id = t.id AND c.is_member GROUP BY t.id ORDER BY t.level`);
    const top = await pool.query(
      `SELECT c.id, c.full_name, c.crm_total_spend, t.name_th AS tier_name FROM customers c LEFT JOIN crm_tiers t ON t.id = c.crm_tier_id
       WHERE c.is_member ORDER BY c.crm_total_spend DESC LIMIT 10`);
    res.json({ days, ...q.rows[0], tiers: tiers.rows, top_spenders: top.rows, weekly: weekly.rows });
  } catch (err) { fail(res, err, "ไม่สามารถโหลดภาพรวมได้"); }
}

// GET /api/crm/audit?page=   (แอดมิน)
async function listAudit(req, res) {
  const page = Math.max(toInt(req.query.page, 1), 1);
  try {
    const { rows } = await pool.query(
      `SELECT a.id, a.action, a.entity, a.entity_id, a.detail, a.created_at, u.full_name AS by_name
       FROM crm_audit_log a LEFT JOIN users u ON u.id = a.user_id ORDER BY a.id DESC LIMIT 50 OFFSET $1`, [(page - 1) * 50]);
    res.json(rows);
  } catch (err) { fail(res, err, "ไม่สามารถโหลดประวัติการใช้งานได้"); }
}

// ── ติดตามลูกค้า (อ่านอย่างเดียว) ────────────────────────────────
// GET /api/crm/followups — ใครควรติดต่อ: วันเกิดใน 7 วัน / วันครบรอบเดือนนี้ / ไม่ได้มาเกิน 90 วัน / สิทธิ์หรือระดับใกล้หมดอายุใน 30 วัน
async function followups(req, res) {
  const base = `c.id AS customer_id, c.full_name, c.phone, c.member_code, c.marketing_consent, t.name_th AS tier_name`;
  const from = `FROM customers c LEFT JOIN crm_tiers t ON t.id = c.crm_tier_id`;
  const live = `c.is_member AND c.member_status = 'active'`;
  const today = `(now() AT TIME ZONE 'Asia/Bangkok')::date`;
  try {
    const q = await pool.query(
      `SELECT 'birthday' AS kind, ${base}, to_char(c.birth_date, 'MM-DD') AS at, NULL::text AS detail ${from}
         WHERE ${live} AND c.birth_date IS NOT NULL
           AND EXISTS (SELECT 1 FROM generate_series(0, 6) g WHERE to_char(${today} + g, 'MM-DD') = to_char(c.birth_date, 'MM-DD'))
       UNION ALL
       SELECT 'anniversary', ${base}, lpad(c.anniversary_month::text, 2, '0') || '-' || lpad(c.anniversary_day::text, 2, '0'), NULL ${from}
         WHERE ${live} AND c.anniversary_month = extract(month FROM ${today})::int AND c.anniversary_day IS NOT NULL
       UNION ALL
       SELECT 'inactive', ${base}, to_char(COALESCE(c.crm_last_visit_at, c.member_since) AT TIME ZONE 'Asia/Bangkok', 'YYYY-MM-DD'),
              (${today} - (COALESCE(c.crm_last_visit_at, c.member_since) AT TIME ZONE 'Asia/Bangkok')::date)::text ${from}
         WHERE ${live} AND COALESCE(c.crm_last_visit_at, c.member_since) < now() - interval '90 days'
       UNION ALL
       SELECT 'expiring', ${base}, to_char(r.expires_at AT TIME ZONE 'Asia/Bangkok', 'YYYY-MM-DD'), w.name_th
         FROM crm_redemptions r JOIN crm_rewards w ON w.id = r.reward_id JOIN customers c ON c.id = r.customer_id LEFT JOIN crm_tiers t ON t.id = c.crm_tier_id
         WHERE ${live} AND r.status = 'issued' AND r.expires_at > now() AND r.expires_at <= now() + interval '30 days'
       UNION ALL
       SELECT 'tier', ${base}, to_char(c.crm_tier_expires_at AT TIME ZONE 'Asia/Bangkok', 'YYYY-MM-DD'), t.name_th ${from}
         WHERE ${live} AND c.crm_tier_expires_at > now() AND c.crm_tier_expires_at <= now() + interval '30 days'
       ORDER BY 1, 8 LIMIT 500`);
    res.json(q.rows);
  } catch (err) { fail(res, err, "ไม่สามารถโหลดรายการติดตามลูกค้าได้"); }
}

// ── รายงาน CRM (แอดมิน · อ่านอย่างเดียว) ─────────────────────────
// แต่ละรายงานคืน { columns: [[key, หัวตาราง]], rows } หน้าเว็บวาดตารางและส่งออก CSV จากชุดเดียวกัน
const DAY = `to_char(x.d, 'YYYY-MM-DD')`;
const TH = (col) => `(${col} AT TIME ZONE 'Asia/Bangkok')::date`;
const REPORTS = {
  members: {
    title: "สมาชิกใหม่รายวัน", desc: "จำนวนคนสมัครในแต่ละวัน", ranged: true,
    columns: [["day", "วันที่"], ["new_members", "สมัครใหม่ (คน)"]],
    sql: `SELECT ${DAY} AS day, count(*)::int AS new_members FROM (SELECT ${TH("member_since")} AS d FROM customers WHERE is_member AND member_since >= now() - make_interval(days => $1)) x GROUP BY x.d ORDER BY x.d DESC`,
  },
  points: {
    title: "แต้มที่แจกและที่ถูกใช้", desc: "รวมรายวัน แยกแต้มเข้า / แต้มออก", ranged: true,
    columns: [["day", "วันที่"], ["given", "แต้มที่ให้"], ["used", "แต้มที่ถูกใช้/หัก"], ["entries", "จำนวนรายการ"]],
    sql: `SELECT ${DAY} AS day, COALESCE(sum(x.points) FILTER (WHERE x.points > 0), 0)::int AS given, COALESCE(-sum(x.points) FILTER (WHERE x.points < 0), 0)::int AS used, count(*)::int AS entries
          FROM (SELECT ${TH("created_at")} AS d, points FROM crm_point_ledger WHERE created_at >= now() - make_interval(days => $1)) x GROUP BY x.d ORDER BY x.d DESC`,
  },
  redemptions: {
    title: "การแลกและใช้สิทธิพิเศษ", desc: "แยกตามรายการสิทธิพิเศษ", ranged: true,
    columns: [["name_th", "สิทธิพิเศษ"], ["issued", "ออกสิทธิ์ (ครั้ง)"], ["used", "ใช้ครบแล้ว"], ["cancelled", "ยกเลิก"], ["points_spent", "แต้มที่ใช้แลก"]],
    sql: `SELECT w.name_th, count(*)::int AS issued, count(*) FILTER (WHERE r.status = 'used')::int AS used, count(*) FILTER (WHERE r.status = 'cancelled')::int AS cancelled,
                 COALESCE(sum(r.points_spent) FILTER (WHERE r.status <> 'cancelled'), 0)::int AS points_spent
          FROM crm_redemptions r JOIN crm_rewards w ON w.id = r.reward_id WHERE r.issued_at >= now() - make_interval(days => $1) GROUP BY w.id ORDER BY issued DESC, w.name_th`,
  },
  tiers: {
    title: "ลูกค้าตามระดับและความถี่", desc: "ใครยังมาอยู่ ใครหายไป (นับจากวันที่มาครั้งล่าสุด)",
    columns: [["name_th", "ระดับ"], ["members", "สมาชิก"], ["d30", "มาใน 30 วัน"], ["d90", "31–90 วัน"], ["gone", "เกิน 90 วัน"], ["never", "ยังไม่เคยซื้อ"], ["spend", "ยอดซื้อสะสมรวม"]],
    sql: `SELECT t.name_th, count(c.id)::int AS members,
                 count(c.id) FILTER (WHERE c.crm_last_visit_at >= now() - interval '30 days')::int AS d30,
                 count(c.id) FILTER (WHERE c.crm_last_visit_at < now() - interval '30 days' AND c.crm_last_visit_at >= now() - interval '90 days')::int AS d90,
                 count(c.id) FILTER (WHERE c.crm_last_visit_at < now() - interval '90 days')::int AS gone,
                 count(c.id) FILTER (WHERE c.crm_last_visit_at IS NULL)::int AS never,
                 COALESCE(sum(c.crm_total_spend), 0)::float AS spend
          FROM crm_tiers t LEFT JOIN customers c ON c.crm_tier_id = t.id AND c.is_member GROUP BY t.id ORDER BY t.level`,
  },
  packages: {
    title: "แพ็กเกจที่เปิดและคงเหลือ", desc: "จำนวนที่เปิด และสิทธิ์ในแพ็กเกจที่ยังไม่ได้ใช้",
    columns: [["name_th", "แพ็กเกจ"], ["opened", "เปิดแล้ว (ครั้ง)"], ["rights_total", "สิทธิ์ทั้งหมด"], ["rights_used", "ใช้ไปแล้ว"], ["rights_left", "คงเหลือ"]],
    sql: `SELECT k.name_th, (SELECT count(*)::int FROM crm_member_packages mp WHERE mp.package_id = k.id) AS opened,
                 COALESCE(sum(r.qty_total), 0)::int AS rights_total, COALESCE(sum(r.qty_used), 0)::int AS rights_used, COALESCE(sum(r.qty_total - r.qty_used), 0)::int AS rights_left
          FROM crm_packages k LEFT JOIN crm_member_packages mp ON mp.package_id = k.id LEFT JOIN crm_redemptions r ON r.member_package_id = mp.id AND r.status <> 'cancelled' AND r.qty_total < 999
          GROUP BY k.id ORDER BY k.id`,
  },
  tier_history: {
    title: "ประวัติการเปลี่ยนระดับ", desc: "ใครขึ้น / ลดระดับเมื่อไร", ranged: true,
    columns: [["at", "วันที่"], ["full_name", "สมาชิก"], ["member_code", "รหัส"], ["from_name", "จากระดับ"], ["to_name", "เป็นระดับ"], ["reason", "เหตุผล"]],
    sql: `SELECT to_char(h.created_at AT TIME ZONE 'Asia/Bangkok', 'YYYY-MM-DD HH24:MI') AS at, c.full_name, c.member_code, f.name_th AS from_name, t.name_th AS to_name, h.reason
          FROM crm_tier_history h JOIN customers c ON c.id = h.customer_id LEFT JOIN crm_tiers f ON f.id = h.from_tier_id LEFT JOIN crm_tiers t ON t.id = h.to_tier_id
          WHERE h.created_at >= now() - make_interval(days => $1) ORDER BY h.id DESC LIMIT 1000`,
  },
  consents: {
    title: "ประกาศ PDPA แต่ละเวอร์ชัน", desc: "จำนวนสมาชิกที่รับทราบในแต่ละเวอร์ชัน",
    columns: [["version", "เวอร์ชัน"], ["effective", "ใช้ตั้งแต่"], ["accepted", "รับทราบ (คน)"], ["marketing", "ยินยอมรับข่าวสาร (คน)"], ["current", "สถานะ"]],
    sql: `SELECT v.version, to_char(v.effective_from AT TIME ZONE 'Asia/Bangkok', 'YYYY-MM-DD') AS effective,
                 (SELECT count(DISTINCT s.customer_id)::int FROM crm_consents s WHERE s.version = v.version AND s.kind = 'terms' AND s.granted) AS accepted,
                 (SELECT count(DISTINCT s.customer_id)::int FROM crm_consents s WHERE s.version = v.version AND s.kind = 'marketing' AND s.granted) AS marketing,
                 CASE WHEN v.is_current THEN 'ใช้งานอยู่' ELSE 'เลิกใช้' END AS current
          FROM crm_consent_versions v ORDER BY v.effective_from DESC, v.version DESC`,
  },
};

// GET /api/crm/reports — รายชื่อรายงาน
function listReports(req, res) {
  res.json(Object.entries(REPORTS).map(([key, r]) => ({ key, title: r.title, desc: r.desc, ranged: !!r.ranged })));
}

// GET /api/crm/reports/:key?days=30
async function runReport(req, res) {
  const r = Object.prototype.hasOwnProperty.call(REPORTS, req.params.key) ? REPORTS[req.params.key] : null;
  if (!r) return res.status(404).json({ error: "ไม่พบรายงานนี้" });
  const days = Math.min(Math.max(toInt(req.query.days, 30), 1), 366);
  try {
    const { rows } = await pool.query(r.sql, r.ranged ? [days] : []);
    res.json({ key: req.params.key, title: r.title, ranged: !!r.ranged, days: r.ranged ? days : null, columns: r.columns, rows });
  } catch (err) { fail(res, err, "ไม่สามารถโหลดรายงานได้"); }
}

// ── ประวัติการแลกสิทธิพิเศษ ทีละรายการ (แอดมิน · อ่านอย่างเดียว) ──────────
// GET /api/crm/redemptions?page=&status=issued|used|cancelled|expired   — ไม่ส่งโค้ดของสิทธิ์ออกไป
async function listRedemptions(req, res) {
  const page = Math.max(toInt(req.query.page, 1), 1);
  const status = String(req.query.status || "");
  if (status && !["issued", "used", "cancelled", "expired"].includes(status)) return res.status(400).json({ error: "สถานะไม่ถูกต้อง" });
  // สิทธิ์ที่ยังไม่ใช้แต่เลยวันหมดอายุแล้ว = หมดอายุ (เหมือนที่หน้าลูกค้าแสดง)
  const SHOW = `CASE WHEN r.status = 'issued' AND r.expires_at IS NOT NULL AND r.expires_at <= now() THEN 'expired' ELSE r.status END`;
  const where = status ? `WHERE ${SHOW} = $1` : ""; const args = status ? [status] : [];
  try {
    const total = await pool.query(`SELECT count(*)::int AS n FROM crm_redemptions r ${where}`, args);
    const { rows } = await pool.query(
      `SELECT r.id, ${SHOW} AS status, r.source, r.points_spent, r.issued_at, r.expires_at, r.used_at, r.qty_total, r.qty_used,
              c.id AS customer_id, c.full_name, c.member_code, w.name_th, w.kind, u.full_name AS by_name
       FROM crm_redemptions r JOIN customers c ON c.id = r.customer_id JOIN crm_rewards w ON w.id = r.reward_id LEFT JOIN users u ON u.id = r.issued_by
       ${where} ORDER BY r.id DESC LIMIT 50 OFFSET $${args.length + 1}`, [...args, (page - 1) * 50]);
    res.json({ total: total.rows[0].n, page, limit: 50, rows });
  } catch (err) { fail(res, err, "ไม่สามารถโหลดประวัติการแลกได้"); }
}

// ── ข้อมูลสำหรับ "สร้างกราฟเอง" ในหน้ารายงาน (แอดมิน · อ่านอย่างเดียว) ─────
// GET /api/crm/chart?metric=&group=day|week|month&days=30   — นับตามเวลาไทย · ช่วงที่ไม่มีข้อมูลได้ 0
// นิยามตัวเลขเดียวกับหน้าภาพรวม (dashboard): แต้มที่แจก = แต้มบวกทุกประเภท · แต้มที่ถูกใช้ = type redeem · ยอดซื้อ = type earn
const CHART = {
  new_members: { title: "สมาชิกใหม่", unit: "คน", from: "customers", col: "member_since", agg: "count(*)", cond: "is_member" },
  points_given: { title: "แต้มที่แจก", unit: "แต้ม", from: "crm_point_ledger", col: "created_at", agg: "sum(points)", cond: "points > 0" },
  points_used: { title: "แต้มที่ถูกใช้", unit: "แต้ม", from: "crm_point_ledger", col: "created_at", agg: "-sum(points)", cond: "type = 'redeem'" },
  earn_amount: { title: "ยอดซื้อที่ให้แต้ม", unit: "บาท", from: "crm_point_ledger", col: "created_at", agg: "sum(amount_baht)", cond: "type = 'earn'" },
};
const CHART_GROUP = { day: 62, week: 366, month: 366 };   // แบ่งตาม → ดูย้อนหลังได้ไม่เกินกี่วัน (กันกราฟมีแท่งมากเกินไป)
async function chartSeries(req, res) {
  const m = Object.prototype.hasOwnProperty.call(CHART, req.query.metric) ? CHART[req.query.metric] : null;
  const group = String(req.query.group || "week");
  if (!m) return res.status(400).json({ error: "ไม่พบข้อมูลที่เลือก" });
  if (!Object.prototype.hasOwnProperty.call(CHART_GROUP, group)) return res.status(400).json({ error: "การแบ่งช่วงไม่ถูกต้อง" });
  const days = Math.min(Math.max(toInt(req.query.days, 30), 1), 366);
  if (days > CHART_GROUP[group]) return res.status(400).json({ error: `แบ่งรายวันดูย้อนหลังได้ไม่เกิน ${CHART_GROUP[group]} วัน` });
  const step = `interval '1 ${group}'`; const nowTh = `(now() AT TIME ZONE 'Asia/Bangkok')`;
  try {
    const { rows } = await pool.query(
      `SELECT to_char(b.s, 'YYYY-MM-DD') AS start,
              COALESCE((SELECT ${m.agg} FROM ${m.from} WHERE ${m.cond} AND ${m.col} >= b.s AT TIME ZONE 'Asia/Bangkok'
                         AND ${m.col} < (b.s + ${step}) AT TIME ZONE 'Asia/Bangkok'), 0)::float AS value
       FROM generate_series(date_trunc('${group}', ${nowTh} - make_interval(days => $1::int - 1)), date_trunc('${group}', ${nowTh}), ${step}) AS b(s)
       ORDER BY b.s`, [days]);
    res.json({ metric: req.query.metric, title: m.title, unit: m.unit, group, days, rows });
  } catch (err) { fail(res, err, "ไม่สามารถโหลดข้อมูลกราฟได้"); }
}

module.exports = {
  listMembers, lookupMember, getMember, registerMember, updateMember, setMemberStatus,
  earnPoints, adjustPoints, cancelLedger,
  listRewards, createReward, updateReward, redeemReward, useRedemption, cancelRedemption,
  addWish, removeWish, listTiers, updateTier, setTierRewards, runTierMaintenance, getRule, setRule, dashboard, listAudit,
  getWelcome, setWelcome, listPackages, savePackage, openPackage,
  createQr, listQr, claimQr, cancelQr, listQrTemplates, createQrTemplate, deleteQrTemplate, memberActivity, currentConsent,
  followups, listReports, runReport, listRedemptions, chartSeries,
};
