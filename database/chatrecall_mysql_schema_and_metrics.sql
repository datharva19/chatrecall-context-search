-- ChatRecall: MySQL 8.0 product analytics starter
-- Synthetic / fictional content only. This is a proposed schema and query pack,
-- not a deployed WhatsApp integration or a production database.

CREATE DATABASE IF NOT EXISTS chatrecall_demo;
USE chatrecall_demo;

CREATE TABLE IF NOT EXISTS chat_messages (
  message_id VARCHAR(12) PRIMARY KEY,
  chat_id VARCHAR(12) NOT NULL,
  chat_name VARCHAR(120) NOT NULL,
  sender VARCHAR(80) NOT NULL,
  sent_at DATETIME NOT NULL,
  message_text TEXT NOT NULL,
  content_type VARCHAR(20) NOT NULL DEFAULT 'text',
  tags VARCHAR(500),
  is_eligible BOOLEAN NOT NULL DEFAULT TRUE,
  deleted_at DATETIME NULL,
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  INDEX idx_chat_sent_at (chat_id, sent_at),
  INDEX idx_eligible (is_eligible, deleted_at)
);

-- Store minimised analytics. Do NOT persist message plaintext in this table.
CREATE TABLE IF NOT EXISTS search_sessions (
  session_id VARCHAR(36) PRIMARY KEY,
  test_id VARCHAR(12) NULL,
  search_mode ENUM('keyword','context') NOT NULL,
  query_category VARCHAR(80) NOT NULL, -- store an intent category, not raw private query text
  scope_type ENUM('selected_chats','all_permitted_chats','single_chat') NOT NULL,
  started_at DATETIME NOT NULL,
  ended_at DATETIME NULL,
  duration_seconds INT NULL,
  completed BOOLEAN NULL,
  selected_message_id VARCHAR(12) NULL,
  confidence_band ENUM('high','medium','low','none') NULL,
  user_confidence_rating TINYINT NULL,
  refinement_count INT NOT NULL DEFAULT 0,
  fallback_used BOOLEAN NOT NULL DEFAULT FALSE,
  privacy_scope_violation BOOLEAN NOT NULL DEFAULT FALSE,
  deleted_message_exposed BOOLEAN NOT NULL DEFAULT FALSE,
  INDEX idx_mode_started (search_mode, started_at),
  INDEX idx_test_mode (test_id, search_mode)
);

CREATE TABLE IF NOT EXISTS search_result_impressions (
  session_id VARCHAR(36) NOT NULL,
  message_id VARCHAR(12) NOT NULL,
  result_rank INT NOT NULL,
  confidence_band ENUM('high','medium','low') NOT NULL,
  opened BOOLEAN NOT NULL DEFAULT FALSE,
  user_relevance_feedback ENUM('relevant','not_relevant','not_rated') DEFAULT 'not_rated',
  PRIMARY KEY (session_id, message_id),
  CONSTRAINT fk_result_session FOREIGN KEY (session_id) REFERENCES search_sessions(session_id),
  CONSTRAINT fk_result_message FOREIGN KEY (message_id) REFERENCES chat_messages(message_id),
  INDEX idx_rank (result_rank)
);

CREATE TABLE IF NOT EXISTS benchmark_tasks (
  test_id VARCHAR(12) PRIMARY KEY,
  task_prompt VARCHAR(500) NOT NULL,
  expected_message_id VARCHAR(12) NOT NULL,
  task_type VARCHAR(80) NOT NULL,
  FOREIGN KEY (expected_message_id) REFERENCES chat_messages(message_id)
);

-- 1) Task completion by search mode
SELECT search_mode,
       COUNT(*) AS sessions,
       SUM(completed = TRUE) AS completed_sessions,
       ROUND(100 * SUM(completed = TRUE) / NULLIF(COUNT(*),0), 1) AS task_completion_pct
FROM search_sessions
GROUP BY search_mode;

-- 2) Top-3 precision on labelled benchmark tasks, by mode
SELECT s.search_mode,
       COUNT(DISTINCT s.session_id) AS benchmark_sessions,
       COUNT(DISTINCT CASE WHEN r.result_rank <= 3 AND r.message_id = b.expected_message_id
                           THEN s.session_id END) AS sessions_with_expected_in_top3,
       ROUND(100 * COUNT(DISTINCT CASE WHEN r.result_rank <= 3 AND r.message_id = b.expected_message_id
                                       THEN s.session_id END)
             / NULLIF(COUNT(DISTINCT s.session_id),0), 1) AS top3_hit_pct
FROM search_sessions s
JOIN benchmark_tasks b ON b.test_id = s.test_id
LEFT JOIN search_result_impressions r ON r.session_id = s.session_id
GROUP BY s.search_mode;

-- 3) High-confidence false-match rate
SELECT s.search_mode,
       ROUND(100 * SUM(CASE WHEN r.confidence_band = 'high'
                             AND r.user_relevance_feedback = 'not_relevant' THEN 1 ELSE 0 END)
             / NULLIF(SUM(r.confidence_band = 'high'),0), 1) AS high_confidence_false_match_pct
FROM search_sessions s
JOIN search_result_impressions r ON r.session_id = s.session_id
GROUP BY s.search_mode;

-- 4) Median time to correct message (MySQL 8 window-function approach)
WITH correct_sessions AS (
  SELECT s.search_mode, s.duration_seconds,
         ROW_NUMBER() OVER (PARTITION BY s.search_mode ORDER BY s.duration_seconds) AS rn,
         COUNT(*) OVER (PARTITION BY s.search_mode) AS n
  FROM search_sessions s
  JOIN benchmark_tasks b ON b.test_id = s.test_id
  WHERE s.completed = TRUE AND s.selected_message_id = b.expected_message_id
    AND s.duration_seconds IS NOT NULL
)
SELECT DISTINCT search_mode,
       AVG(duration_seconds) OVER (PARTITION BY search_mode) AS mean_seconds,
       MAX(CASE WHEN rn IN (FLOOR((n + 1)/2), FLOOR((n + 2)/2)) THEN duration_seconds END)
         OVER (PARTITION BY search_mode) AS median_candidate_seconds
FROM correct_sessions;

-- 5) Privacy guardrail check: any row > 0 blocks the pilot pending investigation
SELECT COUNT(*) AS guardrail_violations
FROM search_sessions
WHERE privacy_scope_violation = TRUE OR deleted_message_exposed = TRUE;

-- 6) Refinement and fallback behaviour
SELECT search_mode,
       AVG(refinement_count) AS avg_refinements,
       ROUND(100 * AVG(fallback_used = TRUE),1) AS fallback_pct
FROM search_sessions
GROUP BY search_mode;

-- Load synthetic_messages.csv and benchmark_tasks.csv using MySQL Workbench's
-- Table Data Import Wizard, then add benchmark tasks to benchmark_tasks.
