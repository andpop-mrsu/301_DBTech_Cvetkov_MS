-- Лабораторная работа 7. Стоматологическая клиника.
-- SQLite 3.37+ (STRICT). Даты ISO 8601, время местное, без часового пояса.
-- День увольнения — первый день, когда сотрудник уже не работает.
-- Цены в копейках, проценты в базисных пунктах (3500 = 35,00%).
-- Запускать для создания НОВОЙ базы. Повторный запуск в той же базе
-- намеренно не удаляет накопленную историю.
PRAGMA foreign_keys = ON;
BEGIN TRANSACTION;

CREATE TABLE employees (
    employee_id INTEGER PRIMARY KEY,
    full_name TEXT NOT NULL CHECK (length(trim(full_name)) > 0),
    job_title TEXT NOT NULL CHECK (length(trim(job_title)) > 0),
    hired_on TEXT NOT NULL CHECK (date(hired_on, '+0 days') IS hired_on),
    dismissed_on TEXT CHECK (dismissed_on IS NULL OR
        (date(dismissed_on, '+0 days') IS dismissed_on AND dismissed_on > hired_on))
) STRICT;

CREATE TABLE specializations (
    specialization_id INTEGER PRIMARY KEY,
    name TEXT NOT NULL UNIQUE CHECK (length(trim(name)) > 0)
) STRICT;

-- Врач — сотрудник, для которого дополнительно известен процент оплаты.
CREATE TABLE doctors (
    doctor_id INTEGER PRIMARY KEY REFERENCES employees(employee_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    salary_bps INTEGER NOT NULL CHECK (salary_bps BETWEEN 0 AND 10000)
) STRICT;

CREATE TABLE doctor_specializations (
    doctor_id INTEGER NOT NULL REFERENCES doctors(doctor_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    specialization_id INTEGER NOT NULL REFERENCES specializations(specialization_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    PRIMARY KEY (doctor_id, specialization_id)
) STRICT;

CREATE TABLE patients (
    patient_id INTEGER PRIMARY KEY,
    full_name TEXT NOT NULL CHECK (length(trim(full_name)) > 0),
    birth_date TEXT NOT NULL CHECK (date(birth_date, '+0 days') IS birth_date),
    phone TEXT NOT NULL CHECK (length(trim(phone)) > 0)
) STRICT;

CREATE TABLE service_categories (
    category_id INTEGER PRIMARY KEY,
    name TEXT NOT NULL UNIQUE CHECK (length(trim(name)) > 0)
) STRICT;

CREATE TABLE services (
    service_id INTEGER PRIMARY KEY,
    category_id INTEGER NOT NULL REFERENCES service_categories(category_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    duration_min INTEGER NOT NULL CHECK (duration_min BETWEEN 1 AND 1440),
    price_kopecks INTEGER NOT NULL CHECK (price_kopecks BETWEEN 0 AND 1000000000),
    UNIQUE (category_id, name)
) STRICT;

-- Врач может оказывать несколько услуг; услуга может быть доступна у нескольких врачей.
-- Вместо удаления исторической связи разрешено пометить её неактивной.
CREATE TABLE doctor_services (
    doctor_id INTEGER NOT NULL REFERENCES doctors(doctor_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    service_id INTEGER NOT NULL REFERENCES services(service_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
    PRIMARY KEY (doctor_id, service_id)
) STRICT;

-- Одна запись — одна процедура у конкретного врача.
-- Сложный приём оформляется несколькими непересекающимися записями.
CREATE TABLE appointments (
    appointment_id INTEGER PRIMARY KEY,
    patient_id INTEGER NOT NULL REFERENCES patients(patient_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    doctor_id INTEGER NOT NULL,
    service_id INTEGER NOT NULL,
    starts_at TEXT NOT NULL CHECK (datetime(starts_at, '+0 seconds') IS starts_at),
    ends_at TEXT NOT NULL CHECK (datetime(ends_at, '+0 seconds') IS ends_at),
    status TEXT NOT NULL DEFAULT 'booked'
        CHECK (status IN ('booked', 'completed', 'cancelled', 'no_show')),
    CHECK (ends_at > starts_at),
    FOREIGN KEY (doctor_id, service_id) REFERENCES doctor_services(doctor_id, service_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT
) STRICT;

-- У одной записи не более одной выполненной процедуры.
-- Стоимость и процент сохраняются отдельно от действующего прейскуранта.
CREATE TABLE performed_procedures (
    appointment_id INTEGER PRIMARY KEY REFERENCES appointments(appointment_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    performed_at TEXT NOT NULL CHECK (datetime(performed_at, '+0 seconds') IS performed_at),
    price_kopecks INTEGER NOT NULL CHECK (price_kopecks BETWEEN 0 AND 1000000000),
    salary_bps INTEGER NOT NULL CHECK (salary_bps BETWEEN 0 AND 10000)
) STRICT;

CREATE INDEX idx_doctor_specializations_spec ON doctor_specializations(specialization_id);
CREATE INDEX idx_doctor_services_service ON doctor_services(service_id);
CREATE INDEX idx_appointments_doctor_time ON appointments(doctor_id, starts_at, ends_at);
CREATE INDEX idx_appointments_patient_time ON appointments(patient_id, starts_at, ends_at);
CREATE INDEX idx_appointments_doctor_service ON appointments(doctor_id, service_id);
CREATE INDEX idx_procedures_date ON performed_procedures(performed_at);

-- Контроль трудоустройства, квалификации и занятости.
CREATE TRIGGER appointment_before_insert
BEFORE INSERT ON appointments
BEGIN
    SELECT CASE WHEN NEW.status = 'completed'
        THEN RAISE(ABORT, 'Record the performed procedure first') END;
    SELECT CASE WHEN NEW.status = 'booked' AND NOT EXISTS (
        SELECT 1 FROM doctor_services ds JOIN employees e ON e.employee_id = ds.doctor_id
        WHERE ds.doctor_id = NEW.doctor_id AND ds.service_id = NEW.service_id
          AND ds.is_active = 1 AND date(NEW.starts_at) >= e.hired_on
          AND (e.dismissed_on IS NULL OR NEW.ends_at <= e.dismissed_on || ' 00:00:00')
    ) THEN RAISE(ABORT, 'Doctor unavailable or service inactive') END;
    SELECT CASE WHEN NEW.status = 'booked' AND EXISTS (
        SELECT 1 FROM appointments a
        WHERE a.status IN ('booked', 'completed')
          AND (a.doctor_id = NEW.doctor_id OR a.patient_id = NEW.patient_id)
          AND a.starts_at < NEW.ends_at AND a.ends_at > NEW.starts_at
    ) THEN RAISE(ABORT, 'Appointment overlaps another appointment') END;
END;

CREATE TRIGGER appointment_before_update
BEFORE UPDATE ON appointments
BEGIN
    SELECT CASE WHEN OLD.status = 'completed'
        THEN RAISE(ABORT, 'Completed appointment is historical') END;
    SELECT CASE WHEN NEW.status = 'completed' AND NOT EXISTS (
        SELECT 1 FROM performed_procedures p WHERE p.appointment_id = NEW.appointment_id
    ) THEN RAISE(ABORT, 'Record the performed procedure first') END;
    SELECT CASE WHEN NEW.status = 'booked' AND NOT EXISTS (
        SELECT 1 FROM doctor_services ds JOIN employees e ON e.employee_id = ds.doctor_id
        WHERE ds.doctor_id = NEW.doctor_id AND ds.service_id = NEW.service_id
          AND ds.is_active = 1 AND date(NEW.starts_at) >= e.hired_on
          AND (e.dismissed_on IS NULL OR NEW.ends_at <= e.dismissed_on || ' 00:00:00')
    ) THEN RAISE(ABORT, 'Doctor unavailable or service inactive') END;
    SELECT CASE WHEN NEW.status IN ('booked', 'completed') AND EXISTS (
        SELECT 1 FROM appointments a
        WHERE a.appointment_id <> OLD.appointment_id
          AND a.status IN ('booked', 'completed')
          AND (a.doctor_id = NEW.doctor_id OR a.patient_id = NEW.patient_id)
          AND a.starts_at < NEW.ends_at AND a.ends_at > NEW.starts_at
    ) THEN RAISE(ABORT, 'Appointment overlaps another appointment') END;
END;

-- Увольнение не удаляет историю. Сначала отменяются/переносятся записи,
-- попадающие за пределы периода трудоустройства.
CREATE TRIGGER employment_before_update
BEFORE UPDATE OF hired_on, dismissed_on ON employees
BEGIN
    SELECT CASE WHEN EXISTS (
        SELECT 1 FROM appointments a
        WHERE a.doctor_id = OLD.employee_id AND a.status IN ('booked', 'completed')
          AND (date(a.starts_at) < NEW.hired_on OR
               (NEW.dismissed_on IS NOT NULL AND a.ends_at > NEW.dismissed_on || ' 00:00:00'))
    ) OR EXISTS (
        SELECT 1 FROM performed_procedures p JOIN appointments a USING (appointment_id)
        WHERE a.doctor_id = OLD.employee_id
          AND (date(p.performed_at) < NEW.hired_on OR
               (NEW.dismissed_on IS NOT NULL AND date(p.performed_at) >= NEW.dismissed_on))
    ) THEN RAISE(ABORT, 'Employment dates conflict with appointments or procedures') END;
END;

CREATE TRIGGER procedure_before_insert
BEFORE INSERT ON performed_procedures
BEGIN
    SELECT CASE WHEN NOT EXISTS (
        SELECT 1 FROM appointments a
        JOIN doctors d ON d.doctor_id = a.doctor_id
        JOIN employees e ON e.employee_id = a.doctor_id
        WHERE a.appointment_id = NEW.appointment_id AND a.status = 'booked'
          AND NEW.performed_at >= a.starts_at
          AND date(NEW.performed_at) >= e.hired_on
          AND (e.dismissed_on IS NULL OR date(NEW.performed_at) < e.dismissed_on)
          AND NEW.salary_bps = d.salary_bps
    ) THEN RAISE(ABORT, 'Invalid performed procedure or pay rate') END;
END;

CREATE TRIGGER procedure_after_insert
AFTER INSERT ON performed_procedures
BEGIN
    UPDATE appointments SET status = 'completed' WHERE appointment_id = NEW.appointment_id;
END;

-- Защита факта оказания услуги и финансовых данных от случайного изменения.
CREATE TRIGGER procedure_no_update BEFORE UPDATE ON performed_procedures
BEGIN
    SELECT RAISE(ABORT, 'Performed procedure is historical');
END;

CREATE TRIGGER procedure_no_delete BEFORE DELETE ON performed_procedures
BEGIN
    SELECT RAISE(ABORT, 'Performed procedure is historical');
END;

-- Отчёт по сотрудникам: статус на текущую дату, включая уволенных.
CREATE VIEW v_employee_status AS
SELECT e.employee_id, e.full_name, e.job_title, e.hired_on, e.dismissed_on,
       CASE WHEN date('now','localtime') < e.hired_on THEN 'not_started'
            WHEN e.dismissed_on IS NOT NULL AND date('now','localtime') >= e.dismissed_on
                 THEN 'dismissed' ELSE 'working' END AS employment_status
FROM employees e;

-- Для зарплаты за произвольный период применяется фильтр по performed_at.
-- Округление до копейки для каждой выполненной процедуры.
CREATE VIEW v_procedure_payroll AS
SELECT p.appointment_id, a.doctor_id, e.full_name AS doctor_name,
       a.patient_id, a.service_id, p.performed_at,
       p.price_kopecks, p.salary_bps,
       (p.price_kopecks * p.salary_bps + 5000) / 10000 AS salary_kopecks
FROM performed_procedures p
JOIN appointments a USING (appointment_id)
JOIN employees e ON e.employee_id = a.doctor_id;

CREATE VIEW v_daily_service_statistics AS
SELECT date(p.performed_at) AS report_date, a.service_id, s.name AS service_name,
       s.category_id, COUNT(*) AS procedure_count, SUM(p.price_kopecks) AS revenue_kopecks
FROM performed_procedures p
JOIN appointments a USING (appointment_id)
JOIN services s ON s.service_id = a.service_id
GROUP BY date(p.performed_at), a.service_id, s.name, s.category_id;

-- Тестовые данные (все имена и контакты условные).
INSERT INTO employees VALUES
    (1, 'Иванов Алексей Петрович', 'Врач-стоматолог', '2023-01-10', NULL),
    (2, 'Петрова Анна Сергеевна', 'Врач-стоматолог', '2024-02-01', NULL),
    (3, 'Сидоров Олег Викторович', 'Врач-стоматолог', '2022-03-15', NULL),
    (4, 'Кузнецова Мария Игоревна', 'Администратор', '2025-01-15', NULL),
    (5, 'Орлова Елена Павловна', 'Медицинская сестра', '2025-03-01', NULL);
INSERT INTO specializations VALUES
    (1, 'Терапевт'), (2, 'Хирург'), (3, 'Ортодонт'), (4, 'Имплантолог');
INSERT INTO doctors VALUES (1, 3500), (2, 4000), (3, 3000);
INSERT INTO doctor_specializations VALUES (1, 1), (2, 2), (2, 4), (3, 3);
INSERT INTO patients VALUES
    (1, 'Смирнова Ирина', '1995-05-12', 'TEST-001'),
    (2, 'Волков Дмитрий', '1988-09-25', 'TEST-002'),
    (3, 'Лебедева Ольга', '2001-02-17', 'TEST-003'),
    (4, 'Морозов Павел', '1990-12-01', 'TEST-004');
INSERT INTO service_categories VALUES
    (1, 'Терапевтическая стоматология'),
    (2, 'Хирургическая стоматология'),
    (3, 'Имплантация'),
    (4, 'Ортодонтия');
INSERT INTO services VALUES
    (1, 1, 'Лечение кариеса', 60, 450000),
    (2, 1, 'Профессиональная гигиена', 45, 350000),
    (3, 2, 'Удаление зуба', 40, 500000),
    (4, 3, 'Установка импланта', 90, 3500000),
    (5, 4, 'Консультация ортодонта', 30, 200000),
    (6, 4, 'Коррекция брекетов', 45, 300000);
INSERT INTO doctor_services (doctor_id, service_id) VALUES
    (1, 1), (1, 2), (2, 3), (2, 4), (3, 5), (3, 6);
INSERT INTO appointments (appointment_id, patient_id, doctor_id, service_id, starts_at, ends_at)
VALUES
    (1, 1, 1, 1, '2026-06-10 09:00:00', '2026-06-10 10:00:00'),
    (2, 2, 2, 3, '2026-06-10 09:00:00', '2026-06-10 09:40:00'),
    (3, 3, 3, 5, '2026-06-11 11:00:00', '2026-06-11 11:30:00'),
    (4, 4, 2, 4, '2026-06-11 13:00:00', '2026-06-11 14:30:00'),
    (5, 2, 1, 2, '2026-06-12 10:00:00', '2026-06-12 10:45:00'),
    (6, 1, 3, 6, '2026-06-15 12:00:00', '2026-06-15 12:45:00'),
    (7, 1, 1, 2, '2027-01-12 09:00:00', '2027-01-12 09:45:00'),
    (8, 3, 2, 3, '2027-01-12 10:00:00', '2027-01-12 10:40:00');
INSERT INTO appointments VALUES
    (9, 4, 1, 1, '2027-01-12 09:00:00', '2027-01-12 10:00:00', 'cancelled'),
    (10, 4, 2, 3, '2026-06-12 15:00:00', '2026-06-12 15:40:00', 'no_show');

-- Фиксируем стоимость оказанной услуги и действовавший процент.
INSERT INTO performed_procedures (appointment_id, performed_at, price_kopecks, salary_bps)
SELECT a.appointment_id, a.ends_at, s.price_kopecks, d.salary_bps
FROM appointments a JOIN services s USING (service_id)
JOIN doctors d USING (doctor_id)
WHERE a.appointment_id BETWEEN 1 AND 6;

-- Меняем прейскурант и процент после оказания услуги: история оплаты не меняется.
UPDATE services SET price_kopecks = 480000 WHERE service_id = 1;
UPDATE doctors SET salary_bps = 3700 WHERE doctor_id = 1;
-- Сотрудник 3 уволен; все его выполненные процедуры остаются доступны.
UPDATE employees SET dismissed_on = '2026-07-01' WHERE employee_id = 3;

COMMIT;

-- Примеры отчётов (для запуска можно скопировать запросы без комментариев).
-- SELECT doctor_id, doctor_name, SUM(salary_kopecks)/100.0 AS salary_rub
-- FROM v_procedure_payroll
-- WHERE performed_at >= '2026-06-01 00:00:00' AND performed_at < '2026-07-01 00:00:00'
-- GROUP BY doctor_id, doctor_name ORDER BY doctor_id;
-- SELECT * FROM v_daily_service_statistics ORDER BY report_date, service_id;
-- SELECT * FROM v_employee_status ORDER BY employee_id;
