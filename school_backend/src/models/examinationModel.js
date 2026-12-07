const pool = require('../config/db');
const { ensureTenantColumn } = require('../utils/tenantIsolation');

let _examSchemaReady = false;
async function ensureExamSchemaOnce() {
  if (_examSchemaReady) return;
  _examSchemaReady = true;
  await ensureTenantColumn('examination').catch(() => {});
  await pool.query('ALTER TABLE examination ALTER COLUMN score TYPE NUMERIC(6,2)').catch(() => {});
}

class Examination {
  // 1. Kaydi ama Update-garee natiijada (tenant-scoped)
  static async saveGrades(studentId, studentName, subject, score, examType, tenantId) {
    await ensureExamSchemaOnce();
    if ((!studentId || studentId === 0) && studentName) {
      try {
        const sRes = await pool.query(
          tenantId 
            ? 'SELECT id FROM students WHERE LOWER(TRIM(name)) = LOWER(TRIM($1)) AND (tenant_id = $2 OR tenant_id IS NULL) LIMIT 1'
            : 'SELECT id FROM students WHERE LOWER(TRIM(name)) = LOWER(TRIM($1)) LIMIT 1',
          tenantId ? [studentName, tenantId] : [studentName]
        );
        if (sRes.rows.length > 0) {
          studentId = sRes.rows[0].id;
        }
      } catch (_) {}
    }

    let query, values;
    if (tenantId) {
      query = `
        INSERT INTO examination (student_id, student_name, subject, score, exam_type, tenant_id)
        VALUES ($1, $2, $3, $4, $5, $6)
        ON CONFLICT (student_id, subject, exam_type) 
        DO UPDATE SET score = EXCLUDED.score, student_name = EXCLUDED.student_name, tenant_id = EXCLUDED.tenant_id;
      `;
      values = [studentId, studentName, subject, score, examType, tenantId];
    } else {
      query = `
        INSERT INTO examination (student_id, student_name, subject, score, exam_type)
        VALUES ($1, $2, $3, $4, $5)
        ON CONFLICT (student_id, subject, exam_type) 
        DO UPDATE SET score = EXCLUDED.score, student_name = EXCLUDED.student_name;
      `;
      values = [studentId, studentName, subject, score, examType];
    }
    try {
      return await pool.query(query, values);
    } catch (err) {
      if (err.message && err.message.includes('integer')) {
        await pool.query('ALTER TABLE examination ALTER COLUMN score TYPE NUMERIC(6,2)').catch(() => {});
        try {
          return await pool.query(query, values);
        } catch (err2) {
          const roundedScore = Math.round(Number(score));
          const fallbackValues = [...values];
          fallbackValues[3] = roundedScore;
          return await pool.query(query, fallbackValues);
        }
      }
      throw err;
    }
  }

  // 2. Soo saar natiijooyinka arday gaar ah (tenant-scoped)
  static async getByStudentId(studentId, tenantId) {
    await ensureExamSchemaOnce();
    let query, values;
    if (tenantId) {
      query = `SELECT * FROM examination WHERE student_id = $1 AND (tenant_id = $2 OR tenant_id IS NULL) ORDER BY id ASC;`;
      values = [studentId, tenantId];
    } else {
      query = `SELECT * FROM examination WHERE student_id = $1 ORDER BY id ASC;`;
      values = [studentId];
    }
    const result = await pool.query(query, values);
    return result.rows;
  }

  // 2B. Soo saar dhammaan natiijooyinka iskuulka halmar (Fast bulk report fetch)
  static async getAll(tenantId) {
    await ensureExamSchemaOnce();
    if (tenantId) {
      const { rows } = await pool.query(
        `SELECT * FROM examination WHERE tenant_id = $1 OR tenant_id IS NULL ORDER BY id ASC;`,
        [tenantId]
      );
      return rows;
    }
    const { rows } = await pool.query(`SELECT * FROM examination ORDER BY id ASC;`);
    return rows;
  }

  // ✅ 3. Tirtir dhamaan xogta (Yearly Reset - tenant-scoped)
  static async deleteAllRecords(tenantId) {
    try {
      let query, values;
      if (tenantId) {
        query = `DELETE FROM examination WHERE tenant_id = $1;`;
        values = [tenantId];
      } else {
        query = `DELETE FROM examination;`;
        values = [];
      }
      const result = await pool.query(query, values);
      console.log(`✅ Xogta waa la tirtiray. Safafda la tirtiray: ${result.rowCount}`);
      return true;
    } catch (error) {
      console.error("❌ Cilad SQL Model:", error.message);
      throw error;
    }
  }
}

module.exports = Examination;