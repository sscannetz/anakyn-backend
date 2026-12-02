-- =====================================================================
-- Anakyn CRM — เฟส 1: แกนสะสมแต้ม  (DRAFT — ยังไม่ได้รันบน Supabase)
-- ปลายทาง: PostgreSQL (Supabase) ตัวเดียวกับ backend ร้าน  D:\anakyn-fullstack\backend
-- ร่างเมื่อ 26 พ.ย. 2569
--
-- หลักการ
--   1) ไม่สร้างตารางลูกค้าใหม่ — ต่อยอดตาราง customers เดิมของร้าน (เพิ่มคอลัมน์อย่างเดียว)
--   2) ไม่สร้างตารางบิลใหม่ — ใช้ตาราง sales เดิม (แต้มผูกกับ sales.id)
--   3) ไม่สร้างตารางพนักงานใหม่ — ใช้ users เดิม (role admin/staff + permissions มี "crm" อยู่แล้ว)
--   4) ประวัติซ่อม/บริการ ใช้ service_orders เดิม (มี customer_id อยู่แล้ว)
--   5) ทุกครั้งที่แต้มเปลี่ยน ต้องผ่านฟังก์ชัน crm_* ในไฟล์นี้เท่านั้น (ล็อกแถว + เขียนสมุดบัญชี)
--   6) ไม่เปิด RLS ตามตารางเดิมของร้าน — เข้าถึงผ่าน backend เท่านั้น
--
-- กติกาแต้มที่พี่ยืนยันแล้ว
--   • 1,000 บาท = 1 แต้ม
--   • ยอดที่ไม่ถึง 1,000 บาท "เก็บทบ" ไปคิดกับบิลถัดไป (customers.crm_spend_carry)
-- กติกาที่ยังเป็นข้อสมมติ (แก้ได้ที่ตาราง crm_point_rules โดยไม่ต้องแก้โค้ด)
--   • คิดจากยอดก่อน VAT หลังหักส่วนลด (sales.total − sales.vat_amount)  ← ยืนยันแล้ว
--   • ระดับสมาชิก 4 ระดับ: Essence / Signature / Prestige / Legacy          ← ยืนยันแล้ว (เกณฑ์ยอดซื้อยังรอ)
-- กติกาที่ยังรอพี่กำหนด (แก้ได้ที่ตาราง crm_point_rules / crm_tiers โดยไม่ต้องแก้โค้ด)
--   • แต้มหมดอายุ 1 ปีแบบมีเงื่อนไขตามระดับ (ตอนนี้ตั้งเป็นไม่หมดอายุไว้ก่อน)  • ตัวคูณแต้มตามระดับ = 1
--   • คอลัมน์เดิม customers.loyalty_points / is_vip / vip_discount_pct ไม่แตะ — CRM เก็บแยก
--
-- ไฟล์นี้รันซ้ำได้ (IF NOT EXISTS / CREATE OR REPLACE) และไม่ลบ/แก้ข้อมูลเดิม
-- =====================================================================

BEGIN;

-- ---------------------------------------------------------------------
-- 1) ระดับสมาชิก
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS crm_tiers (
  id               SMALLSERIAL PRIMARY KEY,
  level            SMALLINT NOT NULL UNIQUE,            -- 1 = ต่ำสุด
  name_th          TEXT NOT NULL,
  name_en          TEXT NOT NULL,
  min_spend        NUMERIC(14,2) NOT NULL DEFAULT 0,    -- ยอดซื้อสะสมขั้นต่ำ (บาท)
  point_multiplier NUMERIC(4,2)  NOT NULL DEFAULT 1 CHECK (point_multiplier > 0),
  tagline_th       TEXT,
  benefits         TEXT,                                -- สิทธิ์ของระดับ คั่นด้วย ' · '
  card_color       TEXT,                                -- สีบัตร
  foil_color       TEXT,                                -- สีโลโก้/ฟอยล์บนบัตร
  is_active        BOOLEAN NOT NULL DEFAULT TRUE,       -- false = ยังไม่เปิดใช้ (ไม่ถูกนำมาเลื่อนระดับ)
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- 2) ต่อยอดตาราง customers เดิม
-- ---------------------------------------------------------------------
ALTER TABLE customers
  ADD COLUMN IF NOT EXISTS is_member          BOOLEAN NOT NULL DEFAULT FALSE,   -- ลูกค้า walk-in เดิม = false จนกว่าจะสมัคร
  ADD COLUMN IF NOT EXISTS member_code        TEXT,                             -- AK-0001
  ADD COLUMN IF NOT EXISTS member_since       TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS member_status      TEXT NOT NULL DEFAULT 'active',   -- active / suspended
  ADD COLUMN IF NOT EXISTS birth_date         DATE,
  ADD COLUMN IF NOT EXISTS gender             TEXT,                             -- female / male / unspecified
  ADD COLUMN IF NOT EXISTS address            TEXT,
  ADD COLUMN IF NOT EXISTS anniversary_month  SMALLINT,
  ADD COLUMN IF NOT EXISTS anniversary_day    SMALLINT,
  ADD COLUMN IF NOT EXISTS ring_size          TEXT,
  ADD COLUMN IF NOT EXISTS pref_metal         TEXT,
  ADD COLUMN IF NOT EXISTS pref_gems          TEXT,
  ADD COLUMN IF NOT EXISTS line_user_id       TEXT,                             -- ID ถาวรจาก LINE (ใช้ร่วมกับ Anakyn Games)
  ADD COLUMN IF NOT EXISTS line_display_name  TEXT,
  ADD COLUMN IF NOT EXISTS line_picture_url   TEXT,
  ADD COLUMN IF NOT EXISTS marketing_consent  BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS crm_tier_id        SMALLINT REFERENCES crm_tiers(id),
  ADD COLUMN IF NOT EXISTS crm_points_earned  INTEGER NOT NULL DEFAULT 0,       -- แต้มที่เคยได้ทั้งหมด (หลังหักรายการที่ยกเลิก)
  ADD COLUMN IF NOT EXISTS crm_points_used    INTEGER NOT NULL DEFAULT 0,       -- แต้มที่ใช้ไปแล้ว
  ADD COLUMN IF NOT EXISTS crm_spend_carry    NUMERIC(14,2) NOT NULL DEFAULT 0, -- เศษยอดซื้อที่ยังไม่ครบ 1 แต้ม ทบไปบิลถัดไป
  ADD COLUMN IF NOT EXISTS crm_total_spend    NUMERIC(14,2) NOT NULL DEFAULT 0, -- ยอดซื้อสะสมที่นับแต้มแล้ว
  ADD COLUMN IF NOT EXISTS crm_visit_count    INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS crm_last_visit_at  TIMESTAMPTZ;

DO $$ BEGIN
  ALTER TABLE customers ADD CONSTRAINT chk_crm_points
    CHECK (crm_points_earned >= 0 AND crm_points_used >= 0 AND crm_points_used <= crm_points_earned);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  ALTER TABLE customers ADD CONSTRAINT chk_crm_member_status CHECK (member_status IN ('active','suspended'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- สมาชิก 1 คน = เบอร์โทร 1 เบอร์ (บังคับเฉพาะคนที่เป็นสมาชิก เพราะข้อมูล walk-in เดิมอาจมีเบอร์ซ้ำ)
CREATE UNIQUE INDEX IF NOT EXISTS uq_customers_member_phone ON customers (phone) WHERE is_member AND phone IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_customers_member_code  ON customers (member_code) WHERE member_code IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_customers_line_user    ON customers (line_user_id) WHERE line_user_id IS NOT NULL;
CREATE SEQUENCE IF NOT EXISTS crm_member_code_seq START 1;

-- ---------------------------------------------------------------------
-- 3) กติกาแต้ม (แถวที่ is_active = true และอยู่ในช่วงวันที่ คือกติกาที่ใช้)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS crm_point_rules (
  id               SERIAL PRIMARY KEY,
  name             TEXT NOT NULL,
  baht_per_unit    NUMERIC(12,2) NOT NULL CHECK (baht_per_unit > 0),   -- 1000
  points_per_unit  INTEGER NOT NULL CHECK (points_per_unit > 0),       -- 1
  carry_remainder  BOOLEAN NOT NULL DEFAULT TRUE,                      -- true = เศษทบไปบิลถัดไป
  expiry_months    INTEGER,                                            -- NULL = แต้มไม่หมดอายุ
  starts_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  ends_at          TIMESTAMPTZ,
  is_active        BOOLEAN NOT NULL DEFAULT TRUE,
  created_by       UUID REFERENCES users(id),
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- 4) สิทธิพิเศษ (ของรางวัล / คูปอง / สมาร์ทโค้ด)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS crm_rewards (
  id               BIGSERIAL PRIMARY KEY,
  kind             TEXT NOT NULL CHECK (kind IN ('reward','coupon','smartcode')),
  name_th          TEXT NOT NULL,
  name_en          TEXT,
  detail           TEXT,
  category         TEXT,
  image_url        TEXT,
  points_cost      INTEGER NOT NULL DEFAULT 0 CHECK (points_cost >= 0),   -- 0 = แจกฟรี
  discount_kind    TEXT CHECK (discount_kind IN ('baht','percent')),      -- NULL = ไม่ใช่ส่วนลด (เช่น บริการ)
  discount_value   NUMERIC(12,2),
  max_discount     NUMERIC(12,2),                                         -- ส่วนลด % ต้องมีเพดาน
  min_spend        NUMERIC(12,2),
  stock_left       INTEGER CHECK (stock_left IS NULL OR stock_left >= 0), -- NULL = ไม่จำกัด
  per_member_limit INTEGER,                                               -- NULL = ไม่จำกัด
  min_tier_level   SMALLINT NOT NULL DEFAULT 1,
  staff_can_issue  BOOLEAN NOT NULL DEFAULT TRUE,
  member_can_issue BOOLEAN NOT NULL DEFAULT TRUE,
  starts_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  ends_at          TIMESTAMPTZ,
  valid_days       INTEGER,                                               -- อายุสิทธิ์หลังแลก (วัน) NULL = ไม่หมดอายุ
  is_active        BOOLEAN NOT NULL DEFAULT TRUE,
  sort_order       INTEGER NOT NULL DEFAULT 0,
  created_by       UUID REFERENCES users(id),
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT chk_percent_cap CHECK (discount_kind IS DISTINCT FROM 'percent' OR max_discount IS NOT NULL)
);

-- ---------------------------------------------------------------------
-- 5) สิทธิ์ที่ลูกค้าแลกไว้ (1 แถว = 1 สิทธิ์)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS crm_redemptions (
  id            BIGSERIAL PRIMARY KEY,
  customer_id   UUID   NOT NULL REFERENCES customers(id),
  reward_id     BIGINT NOT NULL REFERENCES crm_rewards(id),
  code          TEXT   NOT NULL UNIQUE,                     -- โค้ดที่โชว์เป็น QR
  status        TEXT   NOT NULL DEFAULT 'issued' CHECK (status IN ('issued','used','cancelled','expired')),
  points_spent  INTEGER NOT NULL DEFAULT 0,
  channel       TEXT   NOT NULL DEFAULT 'staff' CHECK (channel IN ('staff','member','auto')),
  issued_by     UUID REFERENCES users(id),
  issued_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at    TIMESTAMPTZ,
  used_by       UUID REFERENCES users(id),
  used_at       TIMESTAMPTZ,
  used_sale_id  UUID REFERENCES sales(id),
  cancelled_by  UUID REFERENCES users(id),
  cancelled_at  TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_crm_red_customer ON crm_redemptions (customer_id, issued_at DESC);

-- ---------------------------------------------------------------------
-- 6) สมุดบัญชีแต้ม — ทุกครั้งที่แต้มเปลี่ยนต้องมีแถวที่นี่ (ห้ามแก้/ลบแถว ให้เพิ่มแถวกลับรายการแทน)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS crm_point_ledger (
  id             BIGSERIAL PRIMARY KEY,
  customer_id    UUID NOT NULL REFERENCES customers(id),
  type           TEXT NOT NULL CHECK (type IN ('earn','bonus','welcome','game','redeem','refund','adjust','cancel','expire')),
  points         INTEGER NOT NULL,                          -- + ได้ / − ใช้ (earn ที่ยังไม่ครบแต้ม = 0 ได้)
  amount_baht    NUMERIC(14,2),                             -- ยอดบิลที่นำมาคิด (type = earn)
  carry_before   NUMERIC(14,2),
  carry_after    NUMERIC(14,2),
  sale_id        UUID REFERENCES sales(id),
  receipt_ref    TEXT,                                      -- เลขใบเสร็จที่พนักงานพิมพ์เอง (กรณีไม่ผูกบิลในระบบ)
  redemption_id  BIGINT REFERENCES crm_redemptions(id),
  reverses_id    BIGINT REFERENCES crm_point_ledger(id),    -- แถวนี้กลับรายการของแถวไหน
  rule_id        INTEGER REFERENCES crm_point_rules(id),
  expires_at     TIMESTAMPTZ,
  reason         TEXT,
  created_by     UUID REFERENCES users(id),                 -- NULL = ระบบ / ลูกค้าทำเอง
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_crm_ledger_customer ON crm_point_ledger (customer_id, created_at DESC);
-- บิล 1 ใบให้แต้มได้ครั้งเดียว / รายการ 1 แถวถูกกลับรายการได้ครั้งเดียว
CREATE UNIQUE INDEX IF NOT EXISTS uq_crm_ledger_sale_earn ON crm_point_ledger (sale_id) WHERE type = 'earn' AND sale_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_crm_ledger_reverses  ON crm_point_ledger (reverses_id) WHERE reverses_id IS NOT NULL;

-- ---------------------------------------------------------------------
-- 7) ความยินยอม PDPA
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS crm_consent_versions (
  version        TEXT PRIMARY KEY,                          -- 20261103.001
  content_th     TEXT NOT NULL,
  content_en     TEXT,
  effective_from TIMESTAMPTZ NOT NULL DEFAULT now(),
  is_current     BOOLEAN NOT NULL DEFAULT FALSE,
  created_by     UUID REFERENCES users(id),
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_crm_consent_current ON crm_consent_versions (is_current) WHERE is_current;

CREATE TABLE IF NOT EXISTS crm_consents (
  id           BIGSERIAL PRIMARY KEY,
  customer_id  UUID NOT NULL REFERENCES customers(id),
  kind         TEXT NOT NULL CHECK (kind IN ('terms','marketing')),
  granted      BOOLEAN NOT NULL,
  version      TEXT REFERENCES crm_consent_versions(version),
  channel      TEXT NOT NULL CHECK (channel IN ('staff','member_web','import')),
  recorded_by  UUID REFERENCES users(id),
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()            -- เก็บทุกครั้งที่เปลี่ยน ไม่ทับของเดิม
);
CREATE INDEX IF NOT EXISTS idx_crm_consents_customer ON crm_consents (customer_id, created_at DESC);

-- ---------------------------------------------------------------------
-- 8) Wishlist + ประวัติระดับ + ประวัติการใช้งาน
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS crm_wishlist (
  id           BIGSERIAL PRIMARY KEY,
  customer_id  UUID NOT NULL REFERENCES customers(id) ON DELETE CASCADE,
  product_id   UUID REFERENCES products(id) ON DELETE SET NULL,
  title        TEXT NOT NULL,
  note         TEXT,
  created_by   UUID REFERENCES users(id),
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS crm_tier_history (
  id           BIGSERIAL PRIMARY KEY,
  customer_id  UUID NOT NULL REFERENCES customers(id) ON DELETE CASCADE,
  from_tier_id SMALLINT REFERENCES crm_tiers(id),
  to_tier_id   SMALLINT REFERENCES crm_tiers(id),
  reason       TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS crm_audit_log (
  id          BIGSERIAL PRIMARY KEY,
  user_id     UUID REFERENCES users(id),
  action      TEXT NOT NULL,                                 -- เช่น points.earn / points.cancel / reward.update
  entity      TEXT,
  entity_id   TEXT,
  detail      JSONB NOT NULL DEFAULT '{}',
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_crm_audit_time ON crm_audit_log (created_at DESC);

-- =====================================================================
-- ฟังก์ชัน — backend เรียกใช้ทางนี้ทางเดียว
-- =====================================================================

-- เลื่อนระดับตามยอดซื้อสะสม (เลื่อนขึ้นอย่างเดียว ไม่ลดระดับอัตโนมัติ)
CREATE OR REPLACE FUNCTION crm_refresh_tier(p_customer UUID) RETURNS SMALLINT
LANGUAGE plpgsql AS $$
DECLARE v_old SMALLINT; v_old_level SMALLINT; v_new crm_tiers%ROWTYPE; v_spend NUMERIC;
BEGIN
  SELECT crm_tier_id, crm_total_spend INTO v_old, v_spend FROM customers WHERE id = p_customer;
  SELECT level INTO v_old_level FROM crm_tiers WHERE id = v_old;
  SELECT * INTO v_new FROM crm_tiers WHERE is_active AND min_spend <= v_spend ORDER BY level DESC LIMIT 1;
  IF v_new.id IS NULL OR (v_old_level IS NOT NULL AND v_new.level <= v_old_level) THEN RETURN v_old; END IF;
  UPDATE customers SET crm_tier_id = v_new.id WHERE id = p_customer;
  INSERT INTO crm_tier_history (customer_id, from_tier_id, to_tier_id, reason) VALUES (p_customer, v_old, v_new.id, 'ยอดซื้อสะสมถึงเกณฑ์');
  RETURN v_new.id;
END $$;

-- สมัครสมาชิก (ลูกค้าเดิมหรือสร้างใหม่) — คืน customers.id
CREATE OR REPLACE FUNCTION crm_register_member(p_phone TEXT, p_full_name TEXT, p_user UUID, p_customer UUID DEFAULT NULL) RETURNS UUID
LANGUAGE plpgsql AS $$
DECLARE v_id UUID;
BEGIN
  IF p_phone IS NULL OR btrim(p_phone) = '' THEN RAISE EXCEPTION 'ต้องระบุเบอร์โทร' USING ERRCODE = 'P0001'; END IF;
  IF EXISTS (SELECT 1 FROM customers WHERE is_member AND phone = p_phone AND id IS DISTINCT FROM p_customer) THEN
    RAISE EXCEPTION 'เบอร์โทรนี้เป็นสมาชิกอยู่แล้ว' USING ERRCODE = 'P0001';
  END IF;
  IF p_customer IS NULL THEN
    INSERT INTO customers (full_name, phone) VALUES (p_full_name, p_phone) RETURNING id INTO v_id;
  ELSE
    v_id := p_customer;
    UPDATE customers SET full_name = COALESCE(p_full_name, full_name), phone = p_phone WHERE id = v_id;
  END IF;
  UPDATE customers SET is_member = TRUE, member_since = COALESCE(member_since, now()),
         member_code = COALESCE(member_code, 'AK-' || lpad(nextval('crm_member_code_seq')::text, 4, '0'))
   WHERE id = v_id;
  PERFORM crm_refresh_tier(v_id);
  INSERT INTO crm_audit_log (user_id, action, entity, entity_id) VALUES (p_user, 'member.register', 'customer', v_id::text);
  RETURN v_id;
END $$;

-- ให้แต้มจากยอดซื้อ — เศษทบไปบิลถัดไป · บิลเดียวให้ซ้ำไม่ได้ · คืนแถวสมุดบัญชี
CREATE OR REPLACE FUNCTION crm_earn_points(p_customer UUID, p_amount NUMERIC, p_user UUID,
                                           p_sale UUID DEFAULT NULL, p_receipt TEXT DEFAULT NULL, p_reason TEXT DEFAULT NULL)
RETURNS crm_point_ledger LANGUAGE plpgsql AS $$
DECLARE c customers%ROWTYPE; r crm_point_rules%ROWTYPE; v_mult NUMERIC := 1;
        v_total NUMERIC; v_units BIGINT; v_pts INTEGER; v_carry NUMERIC; v_row crm_point_ledger;
BEGIN
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'ยอดซื้อต้องมากกว่า 0' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO c FROM customers WHERE id = p_customer FOR UPDATE;
  IF NOT FOUND OR NOT c.is_member THEN RAISE EXCEPTION 'ไม่พบสมาชิก' USING ERRCODE = 'P0001'; END IF;
  IF c.member_status <> 'active' THEN RAISE EXCEPTION 'สมาชิกถูกระงับ' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO r FROM crm_point_rules WHERE is_active AND starts_at <= now() AND (ends_at IS NULL OR ends_at > now())
   ORDER BY starts_at DESC LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'ยังไม่ได้ตั้งกติกาแต้ม' USING ERRCODE = 'P0001'; END IF;
  SELECT point_multiplier INTO v_mult FROM crm_tiers WHERE id = c.crm_tier_id;
  v_mult := COALESCE(v_mult, 1);

  v_total := (CASE WHEN r.carry_remainder THEN c.crm_spend_carry ELSE 0 END) + p_amount;
  v_units := GREATEST(floor(v_total / r.baht_per_unit), 0);
  v_pts   := floor(v_units * r.points_per_unit * v_mult);
  v_carry := CASE WHEN r.carry_remainder THEN v_total - v_units * r.baht_per_unit ELSE 0 END;

  INSERT INTO crm_point_ledger (customer_id, type, points, amount_baht, carry_before, carry_after, sale_id, receipt_ref, rule_id, expires_at, reason, created_by)
  VALUES (p_customer, 'earn', v_pts, p_amount, c.crm_spend_carry, v_carry, p_sale, p_receipt, r.id,
          CASE WHEN r.expiry_months IS NULL THEN NULL ELSE now() + make_interval(months => r.expiry_months) END, p_reason, p_user)
  RETURNING * INTO v_row;

  UPDATE customers SET crm_points_earned = crm_points_earned + v_pts, crm_spend_carry = v_carry,
         crm_total_spend = crm_total_spend + p_amount, crm_visit_count = crm_visit_count + 1, crm_last_visit_at = now()
   WHERE id = p_customer;
  PERFORM crm_refresh_tier(p_customer);
  INSERT INTO crm_audit_log (user_id, action, entity, entity_id, detail)
  VALUES (p_user, 'points.earn', 'ledger', v_row.id::text, jsonb_build_object('amount', p_amount, 'points', v_pts));
  RETURN v_row;
END $$;

-- ให้แต้มจากบิลในระบบร้าน — คิดจากยอดก่อน VAT หลังหักส่วนลด (total − vat_amount)
CREATE OR REPLACE FUNCTION crm_earn_from_sale(p_sale UUID, p_user UUID) RETURNS crm_point_ledger
LANGUAGE plpgsql AS $$
DECLARE s sales%ROWTYPE;
BEGIN
  SELECT * INTO s FROM sales WHERE id = p_sale;
  IF NOT FOUND THEN RAISE EXCEPTION 'ไม่พบบิล' USING ERRCODE = 'P0001'; END IF;
  IF s.status <> 'completed' THEN RAISE EXCEPTION 'บิลนี้ยังไม่สำเร็จหรือถูกยกเลิก' USING ERRCODE = 'P0001'; END IF;
  IF s.customer_id IS NULL THEN RAISE EXCEPTION 'บิลนี้ไม่ได้ระบุลูกค้า' USING ERRCODE = 'P0001'; END IF;
  IF EXISTS (SELECT 1 FROM crm_point_ledger WHERE sale_id = p_sale AND type = 'earn') THEN
    RAISE EXCEPTION 'บิลนี้ให้แต้มไปแล้ว' USING ERRCODE = 'P0001';
  END IF;
  RETURN crm_earn_points(s.customer_id, s.total - COALESCE(s.vat_amount, 0), p_user, p_sale, s.sale_no);
END $$;

-- แต้มพิเศษ / ปรับแต้มด้วยมือ (บวกหรือลบ) — ต้องมีเหตุผลเสมอ
CREATE OR REPLACE FUNCTION crm_adjust_points(p_customer UUID, p_points INTEGER, p_user UUID, p_reason TEXT, p_type TEXT DEFAULT 'adjust')
RETURNS crm_point_ledger LANGUAGE plpgsql AS $$
DECLARE c customers%ROWTYPE; v_row crm_point_ledger;
BEGIN
  IF p_points = 0 THEN RAISE EXCEPTION 'จำนวนแต้มต้องไม่เป็น 0' USING ERRCODE = 'P0001'; END IF;
  IF p_reason IS NULL OR btrim(p_reason) = '' THEN RAISE EXCEPTION 'ต้องระบุเหตุผล' USING ERRCODE = 'P0001'; END IF;
  IF p_type NOT IN ('adjust','bonus','welcome','game') THEN RAISE EXCEPTION 'ประเภทไม่ถูกต้อง' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO c FROM customers WHERE id = p_customer FOR UPDATE;
  IF NOT FOUND OR NOT c.is_member THEN RAISE EXCEPTION 'ไม่พบสมาชิก' USING ERRCODE = 'P0001'; END IF;
  IF p_points < 0 AND c.crm_points_earned - c.crm_points_used < -p_points THEN
    RAISE EXCEPTION 'แต้มคงเหลือไม่พอให้หัก' USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO crm_point_ledger (customer_id, type, points, reason, created_by) VALUES (p_customer, p_type, p_points, p_reason, p_user) RETURNING * INTO v_row;
  UPDATE customers SET crm_points_earned = crm_points_earned + p_points WHERE id = p_customer;
  INSERT INTO crm_audit_log (user_id, action, entity, entity_id, detail)
  VALUES (p_user, 'points.' || p_type, 'ledger', v_row.id::text, jsonb_build_object('points', p_points, 'reason', p_reason));
  RETURN v_row;
END $$;

-- ยกเลิกรายการได้แต้ม (เช่น ยกเลิกบิล / บันทึกผิด) — คืนเศษยอดและยอดสะสมด้วย
CREATE OR REPLACE FUNCTION crm_cancel_earn(p_ledger BIGINT, p_user UUID, p_reason TEXT)
RETURNS crm_point_ledger LANGUAGE plpgsql AS $$
DECLARE o crm_point_ledger; c customers%ROWTYPE; v_row crm_point_ledger; v_dcarry NUMERIC;
BEGIN
  IF p_reason IS NULL OR btrim(p_reason) = '' THEN RAISE EXCEPTION 'ต้องระบุเหตุผล' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO o FROM crm_point_ledger WHERE id = p_ledger;
  IF NOT FOUND OR o.type NOT IN ('earn','bonus','welcome','adjust','game') OR o.points < 0 THEN
    RAISE EXCEPTION 'รายการนี้ยกเลิกไม่ได้' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO c FROM customers WHERE id = o.customer_id FOR UPDATE;
  IF EXISTS (SELECT 1 FROM crm_point_ledger WHERE reverses_id = p_ledger) THEN RAISE EXCEPTION 'รายการนี้ถูกยกเลิกไปแล้ว' USING ERRCODE = 'P0001'; END IF;
  IF c.crm_points_earned - c.crm_points_used < o.points THEN
    RAISE EXCEPTION 'ลูกค้าใช้แต้มจากรายการนี้ไปแล้ว ต้องยกเลิกสิทธิ์ที่แลกก่อน' USING ERRCODE = 'P0001';
  END IF;
  v_dcarry := COALESCE(o.carry_after - o.carry_before, 0);
  INSERT INTO crm_point_ledger (customer_id, type, points, amount_baht, carry_before, carry_after, sale_id, reverses_id, reason, created_by)
  VALUES (o.customer_id, 'cancel', -o.points, -o.amount_baht, c.crm_spend_carry, c.crm_spend_carry - v_dcarry, o.sale_id, o.id, p_reason, p_user)
  RETURNING * INTO v_row;
  UPDATE customers SET crm_points_earned = crm_points_earned - o.points, crm_spend_carry = crm_spend_carry - v_dcarry,
         crm_total_spend = crm_total_spend - COALESCE(o.amount_baht, 0),
         crm_visit_count = GREATEST(crm_visit_count - (CASE WHEN o.type = 'earn' THEN 1 ELSE 0 END), 0)
   WHERE id = o.customer_id;
  INSERT INTO crm_audit_log (user_id, action, entity, entity_id, detail)
  VALUES (p_user, 'points.cancel', 'ledger', o.id::text, jsonb_build_object('points', -o.points, 'reason', p_reason));
  RETURN v_row;
END $$;

-- แลกรับสิทธิ์ — ล็อกลูกค้า + ล็อกสต็อก กันแลกซ้อน · คืนแถวสิทธิ์ (มีโค้ด)
CREATE OR REPLACE FUNCTION crm_issue_reward(p_customer UUID, p_reward BIGINT, p_user UUID DEFAULT NULL, p_channel TEXT DEFAULT 'staff')
RETURNS crm_redemptions LANGUAGE plpgsql AS $$
DECLARE c customers%ROWTYPE; w crm_rewards%ROWTYPE; v_level SMALLINT; v_cnt INTEGER; v_red crm_redemptions; v_code TEXT;
BEGIN
  SELECT * INTO c FROM customers WHERE id = p_customer FOR UPDATE;
  IF NOT FOUND OR NOT c.is_member OR c.member_status <> 'active' THEN RAISE EXCEPTION 'ไม่พบสมาชิก หรือสมาชิกถูกระงับ' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO w FROM crm_rewards WHERE id = p_reward FOR UPDATE;
  IF NOT FOUND OR NOT w.is_active OR w.starts_at > now() OR (w.ends_at IS NOT NULL AND w.ends_at <= now()) THEN
    RAISE EXCEPTION 'สิทธิพิเศษนี้ยังไม่เปิดหรือหมดเขตแล้ว' USING ERRCODE = 'P0001';
  END IF;
  IF (p_channel = 'staff' AND NOT w.staff_can_issue) OR (p_channel = 'member' AND NOT w.member_can_issue) THEN
    RAISE EXCEPTION 'ช่องทางนี้แลกสิทธิ์นี้ไม่ได้' USING ERRCODE = 'P0001';
  END IF;
  SELECT COALESCE(level, 1) INTO v_level FROM crm_tiers WHERE id = c.crm_tier_id;
  IF COALESCE(v_level, 1) < w.min_tier_level THEN RAISE EXCEPTION 'ระดับสมาชิกไม่ถึง' USING ERRCODE = 'P0001'; END IF;
  IF w.stock_left IS NOT NULL AND w.stock_left <= 0 THEN RAISE EXCEPTION 'สิทธิ์หมดแล้ว' USING ERRCODE = 'P0001'; END IF;
  IF w.per_member_limit IS NOT NULL THEN
    SELECT count(*) INTO v_cnt FROM crm_redemptions WHERE customer_id = p_customer AND reward_id = p_reward AND status IN ('issued','used');
    IF v_cnt >= w.per_member_limit THEN RAISE EXCEPTION 'แลกครบจำนวนที่กำหนดแล้ว' USING ERRCODE = 'P0001'; END IF;
  END IF;
  IF c.crm_points_earned - c.crm_points_used < w.points_cost THEN
    RAISE EXCEPTION 'แต้มไม่พอ ขาดอีก % แต้ม', w.points_cost - (c.crm_points_earned - c.crm_points_used) USING ERRCODE = 'P0001';
  END IF;

  v_code := 'AKG-' || upper(substr(md5(random()::text || clock_timestamp()::text), 1, 4)) || '-' || upper(substr(md5(random()::text), 1, 4));
  INSERT INTO crm_redemptions (customer_id, reward_id, code, points_spent, channel, issued_by, expires_at)
  VALUES (p_customer, p_reward, v_code, w.points_cost, p_channel, p_user,
          CASE WHEN w.valid_days IS NULL THEN NULL ELSE now() + make_interval(days => w.valid_days) END)
  RETURNING * INTO v_red;
  IF w.stock_left IS NOT NULL THEN UPDATE crm_rewards SET stock_left = stock_left - 1 WHERE id = p_reward; END IF;
  IF w.points_cost > 0 THEN
    INSERT INTO crm_point_ledger (customer_id, type, points, redemption_id, reason, created_by)
    VALUES (p_customer, 'redeem', -w.points_cost, v_red.id, w.name_th, p_user);
    UPDATE customers SET crm_points_used = crm_points_used + w.points_cost WHERE id = p_customer;
  END IF;
  INSERT INTO crm_audit_log (user_id, action, entity, entity_id, detail)
  VALUES (p_user, 'reward.issue', 'redemption', v_red.id::text, jsonb_build_object('reward', p_reward, 'points', w.points_cost));
  RETURN v_red;
END $$;

-- พนักงานยืนยันใช้สิทธิ์ที่ร้าน (สแกนโค้ด)
CREATE OR REPLACE FUNCTION crm_use_redemption(p_code TEXT, p_user UUID, p_sale UUID DEFAULT NULL)
RETURNS crm_redemptions LANGUAGE plpgsql AS $$
DECLARE v crm_redemptions;
BEGIN
  SELECT * INTO v FROM crm_redemptions WHERE code = p_code FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ไม่พบโค้ดนี้' USING ERRCODE = 'P0001'; END IF;
  IF v.status <> 'issued' THEN RAISE EXCEPTION 'โค้ดนี้ใช้ไม่ได้แล้ว (สถานะ %)', v.status USING ERRCODE = 'P0001'; END IF;
  IF v.expires_at IS NOT NULL AND v.expires_at <= now() THEN
    UPDATE crm_redemptions SET status = 'expired' WHERE id = v.id;
    RAISE EXCEPTION 'โค้ดนี้หมดอายุแล้ว' USING ERRCODE = 'P0001';
  END IF;
  UPDATE crm_redemptions SET status = 'used', used_by = p_user, used_at = now(), used_sale_id = p_sale WHERE id = v.id RETURNING * INTO v;
  INSERT INTO crm_audit_log (user_id, action, entity, entity_id) VALUES (p_user, 'reward.use', 'redemption', v.id::text);
  RETURN v;
END $$;

-- ยกเลิกสิทธิ์ที่ยังไม่ได้ใช้ — คืนแต้มและคืนสต็อก
CREATE OR REPLACE FUNCTION crm_cancel_redemption(p_id BIGINT, p_user UUID DEFAULT NULL)
RETURNS crm_redemptions LANGUAGE plpgsql AS $$
DECLARE v crm_redemptions; c customers%ROWTYPE;
BEGIN
  SELECT * INTO v FROM crm_redemptions WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'ไม่พบรายการ' USING ERRCODE = 'P0001'; END IF;
  SELECT * INTO c FROM customers WHERE id = v.customer_id FOR UPDATE;
  SELECT * INTO v FROM crm_redemptions WHERE id = p_id FOR UPDATE;
  IF v.status <> 'issued' THEN RAISE EXCEPTION 'ยกเลิกได้เฉพาะสิทธิ์ที่ยังไม่ได้ใช้' USING ERRCODE = 'P0001'; END IF;
  UPDATE crm_redemptions SET status = 'cancelled', cancelled_by = p_user, cancelled_at = now() WHERE id = p_id RETURNING * INTO v;
  UPDATE crm_rewards SET stock_left = stock_left + 1 WHERE id = v.reward_id AND stock_left IS NOT NULL;
  IF v.points_spent > 0 THEN
    INSERT INTO crm_point_ledger (customer_id, type, points, redemption_id, reason, created_by)
    VALUES (v.customer_id, 'refund', v.points_spent, v.id, 'ยกเลิกสิทธิพิเศษ', p_user);
    UPDATE customers SET crm_points_used = crm_points_used - v.points_spent WHERE id = v.customer_id;
  END IF;
  INSERT INTO crm_audit_log (user_id, action, entity, entity_id) VALUES (p_user, 'reward.cancel', 'redemption', v.id::text);
  RETURN v;
END $$;

-- =====================================================================
-- ข้อมูลตั้งต้น (ใส่เฉพาะเมื่อยังไม่มี)
-- =====================================================================
INSERT INTO crm_point_rules (name, baht_per_unit, points_per_unit, carry_remainder)
SELECT '1,000 บาท = 1 แต้ม (เศษทบบิลถัดไป)', 1000, 1, TRUE
WHERE NOT EXISTS (SELECT 1 FROM crm_point_rules);

-- ระดับสมาชิก 4 ระดับตามแบบบัตรของร้าน
-- ⚠ เกณฑ์ยอดซื้อของระดับ 2–4 ยังรอพี่กำหนด จึงปิดไว้ก่อน (is_active = false) ทุกคนจะเริ่มที่ Essence
--   ตั้งเกณฑ์แล้วเปิดใช้:  UPDATE crm_tiers SET min_spend = ..., is_active = TRUE WHERE level = 2;
INSERT INTO crm_tiers (level, name_th, name_en, min_spend, tagline_th, benefits, card_color, foil_color, is_active)
SELECT * FROM (VALUES
  (1::smallint, 'Essence',   'Essence',   0::numeric, 'เริ่มต้นความสัมพันธ์ที่สวยงาม',   'Lifetime Cleaning · Jewellery Check · Birthday Gift · Exclusive Invite', 'Warm Grey', 'Silver', TRUE),
  (2::smallint, 'Signature', 'Signature', 0::numeric, 'เอกลักษณ์แห่งความใส่ใจ',         'Everything in Essence · Priority Service · Free Resize · Premium Gift Wrap · Preview Collection', 'Burgundy', 'Rose Gold', FALSE),
  (3::smallint, 'Prestige',  'Prestige',  0::numeric, 'ประสบการณ์เหนือระดับ',           'Everything in Signature · Upgrade Program · Private Appointment · Anniversary Gift · Priority Repair', 'Charcoal', 'Champagne Gold', FALSE),
  (4::smallint, 'Legacy',    'Legacy',    0::numeric, 'สิทธิพิเศษเพื่อคุณตลอดชีวิต',      'Everything in Prestige · Personal Advisor · Bespoke Design · Exclusive Events · Concierge Service', 'Matte Black', 'Mirror Gold', FALSE)
) v WHERE NOT EXISTS (SELECT 1 FROM crm_tiers);

COMMIT;
