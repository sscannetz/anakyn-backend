-- =====================================================================
-- Anakyn Games — ร่างฐานข้อมูลผู้เล่น + แต้มสะสม (โครงตารางอย่างเดียว)
-- ปลายทาง: Supabase (PostgreSQL) ตัวเดียวกับ backend ร้าน (D:\anakyn-fullstack\backend)
-- ร่างเมื่อ 15 ต.ค. 2569
--
-- โครงสร้าง
--   1) game_players        1 แถว = ลูกค้า 1 คน (ตารางสรุปตามที่พี่ขอ)
--   2) game_sessions       1 แถว = กดเริ่มเกม 1 ครั้ง (ไว้นับจำนวนเข้าเล่น / ตรวจผล / เพดานแต้มต่อวัน)
--   3) point_transactions  สมุดบัญชีแต้ม ได้ (+) / ใช้ (−) ทุกรายการ ตรวจย้อนหลังได้
--   4) rewards             รายการของรางวัล / ส่วนลด และแต้มที่ต้องใช้แลก
--
-- ติดตั้ง 2 ธ.ค. 2569 พร้อม Anakyn CRM ตามที่พี่สั่ง: "ใส่แค่ตารางใน database ทิ้งไว้แบบนั้นก่อน"
--   ยังไม่มีโค้ดใช้ตารางชุดนี้ · ยังไม่รวมแต้มกับ CRM (ตารางแต้มของ CRM คือ crm_point_ledger คนละชุดกัน)
--   ตัวกันการเข้าถึงจากภายนอก (RLS) เปิดให้ใน migration_crm_004_security_rls.sql
-- =====================================================================

BEGIN;

-- ---------------------------------------------------------------------
-- 1) ผู้เล่น (ตารางสรุป)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS game_players (
  id                   BIGSERIAL PRIMARY KEY,
  line_user_id         TEXT NOT NULL UNIQUE,              -- ID ถาวรจาก LINE (ชื่อเปลี่ยนได้ แต่ ID ไม่เปลี่ยน)
  line_display_name    TEXT NOT NULL,                     -- ชื่อ LINE
  line_picture_url     TEXT,                              -- รูปโปรไฟล์ LINE

  match_score          NUMERIC(10,1) NOT NULL DEFAULT 0,  -- คะแนนเกมจับคู่ (รวมทุกครั้งที่ผ่านด่าน)
  match_max_level      SMALLINT      NOT NULL DEFAULT 0,  -- ด่านสูงสุดที่ผ่าน เกมจับคู่ (0 = ยังไม่ผ่าน, 11 = ด่านโบนัส)
  swap_score           BIGINT        NOT NULL DEFAULT 0,  -- คะแนนเกม swap (รวมทุกครั้งที่ผ่านด่าน)
  swap_max_level       SMALLINT      NOT NULL DEFAULT 0,  -- ด่านสูงสุดที่ผ่าน เกม swap

  points_earned        INTEGER NOT NULL DEFAULT 0,        -- แต้มรวมที่ได้จากทั้ง 2 เกม (แปลงแล้ว)
  points_used          INTEGER NOT NULL DEFAULT 0,        -- แต้มที่ใช้ไปแล้ว
  points_available     INTEGER GENERATED ALWAYS AS (points_earned - points_used) STORED, -- แต้มที่ใช้ได้

  play_count           INTEGER NOT NULL DEFAULT 0,        -- จำนวนครั้งที่กด "เริ่มเกม" (ทั้ง 2 เกม)

  tutorial_match_done  BOOLEAN NOT NULL DEFAULT FALSE,    -- ผ่านการสอนเล่นเกมจับคู่แล้วหรือยัง
  tutorial_swap_done   BOOLEAN NOT NULL DEFAULT FALSE,    -- ผ่านการสอนเล่นเกม swap แล้วหรือยัง

  first_login_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_login_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at           TIMESTAMPTZ NOT NULL DEFAULT now(),

  CONSTRAINT chk_points_nonneg CHECK (points_earned >= 0 AND points_used >= 0 AND points_used <= points_earned),
  CONSTRAINT chk_levels CHECK (match_max_level BETWEEN 0 AND 11 AND swap_max_level >= 0)
);

-- ---------------------------------------------------------------------
-- 2) รอบการเล่น (สร้างแถวทุกครั้งที่กดเริ่มเกม)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS game_sessions (
  id              BIGSERIAL PRIMARY KEY,
  player_id       BIGINT   NOT NULL REFERENCES game_players(id) ON DELETE CASCADE,
  game            TEXT     NOT NULL CHECK (game IN ('match','swap')),
  level           SMALLINT NOT NULL,                     -- เกมจับคู่: 1–10, 11 = โบนัส
  started_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  finished_at     TIMESTAMPTZ,
  result          TEXT CHECK (result IN ('win','lose','quit')),
  score           NUMERIC(12,1),                         -- คะแนนรอบนี้
  stars           SMALLINT CHECK (stars BETWEEN 0 AND 3), -- เฉพาะเกม swap
  points_awarded  INTEGER NOT NULL DEFAULT 0             -- แต้มที่ได้จริงรอบนี้ (หลังหักเพดานรายวัน)
);
CREATE INDEX IF NOT EXISTS idx_sessions_player_time ON game_sessions (player_id, started_at DESC);

-- ---------------------------------------------------------------------
-- 3) ของรางวัล / ส่วนลด (แอดมินแก้แต้มที่ใช้แลกได้เอง)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS rewards (
  id            BIGSERIAL PRIMARY KEY,
  code          TEXT NOT NULL UNIQUE,                    -- เช่น COUPON100
  name          TEXT NOT NULL,
  kind          TEXT NOT NULL CHECK (kind IN ('percent','baht','gift')),
  value         NUMERIC(10,2),                           -- 5 = 5% หรือ 100 = 100 บาท (ของกำนัลเว้นว่าง)
  max_discount  NUMERIC(10,2),                           -- ลดสูงสุดกี่บาท (สำหรับส่วนลด %)
  min_spend     NUMERIC(10,2),                           -- ยอดซื้อขั้นต่ำ
  points_cost   INTEGER NOT NULL CHECK (points_cost > 0),
  stock         INTEGER,                                 -- ของกำนัลมีจำกัด (NULL = ไม่จำกัด)
  active        BOOLEAN NOT NULL DEFAULT TRUE,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- 4) สมุดบัญชีแต้ม (ทุกครั้งที่แต้มเปลี่ยน ต้องมีแถวที่นี่)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS point_transactions (
  id           BIGSERIAL PRIMARY KEY,
  player_id    BIGINT  NOT NULL REFERENCES game_players(id) ON DELETE CASCADE,
  type         TEXT    NOT NULL CHECK (type IN ('earn','redeem','adjust','refund')),
  points       INTEGER NOT NULL CHECK (points <> 0),     -- + ได้แต้ม / − ใช้แต้ม
  session_id   BIGINT REFERENCES game_sessions(id) ON DELETE SET NULL,  -- มาจากรอบเล่นไหน (type=earn)
  reward_id    BIGINT REFERENCES rewards(id),            -- แลกอะไร (type=redeem)
  redeem_code  TEXT UNIQUE,                              -- โค้ดที่ลูกค้าเอาไปใช้ที่ร้าน
  redeemed_at_shop TIMESTAMPTZ,                          -- พนักงานกดยืนยันใช้โค้ดที่ร้านแล้ว
  note         TEXT,
  created_by   TEXT NOT NULL DEFAULT 'system',           -- 'system' หรือชื่อพนักงาน (กรณีปรับแต้มเอง)
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_pt_player_time ON point_transactions (player_id, created_at DESC);

COMMIT;

-- =====================================================================
-- ตัวอย่างคำสั่งที่ backend จะใช้ (ไม่ต้องรัน — ไว้ดูประกอบ)
-- =====================================================================
-- (ก) Login ด้วย LINE: สร้างผู้เล่นใหม่ หรืออัปเดตชื่อ/รูปล่าสุด
--   INSERT INTO game_players (line_user_id, line_display_name, line_picture_url)
--   VALUES ($1,$2,$3)
--   ON CONFLICT (line_user_id) DO UPDATE
--     SET line_display_name=EXCLUDED.line_display_name, line_picture_url=EXCLUDED.line_picture_url,
--         last_login_at=now(), updated_at=now()
--   RETURNING *;
--
-- (ข) กดเริ่มเกม: เปิดรอบเล่น + นับจำนวนเข้าเล่น
--   INSERT INTO game_sessions (player_id, game, level) VALUES ($1,$2,$3) RETURNING id;
--   UPDATE game_players SET play_count=play_count+1, updated_at=now() WHERE id=$1;
--
-- (ค) แต้มที่ได้วันนี้ (ไว้เช็กเพดานต่อวัน · นับตามเวลาไทย)
--   SELECT COALESCE(SUM(points),0) FROM point_transactions
--   WHERE player_id=$1 AND type='earn'
--     AND created_at >= (date_trunc('day', now() AT TIME ZONE 'Asia/Bangkok') AT TIME ZONE 'Asia/Bangkok');
--
-- (ง) แลกรางวัล (ทำใน transaction เดียว กันแลกซ้อน)
--   SELECT points_available FROM game_players WHERE id=$1 FOR UPDATE;
--   -- ถ้าแต้มพอ:
--   INSERT INTO point_transactions (player_id,type,points,reward_id,redeem_code) VALUES ($1,'redeem',-$cost,$rid,$code);
--   UPDATE game_players SET points_used=points_used+$cost, updated_at=now() WHERE id=$1;
