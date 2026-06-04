-- ============================================================================
--  COMP40725 - Introduction to Relational Databases and SQL Programming
--  Final Project: Movie Review Aggregation Database 
--  Author : Raushan Nerkar | 25203069
-- ============================================================================

DROP DATABASE IF EXISTS movies_rta;
CREATE DATABASE movies_rta CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE movies_rta;

-- *********************************************************************************
--  SECTION 1 - CORE ENTITY TABLES (refactored from the practicals movies_db_v2)
--
--  Key refactors vs base schema:
--    - `people`           : NEW. Normalises person attributes out of
--                           feature_work and feature_role (removes transitive
--                           FDs on person -> gender/ethnicity).
--    - `genres`           : DROPPED. Replaced by `genre_types` + `feature_genres`
--                           (fixes the 1NF/3NF violation of 14 parallel columns).
--    - `budget` / `domestic_gross` / `international_gross` : MERGED into
--                           single `financials` table with a `revenue_type`
--                           discriminator.
--    - `studios`          : NEW. Lifted out of `franchises` (and added to
--                          `features`) so a studio is a first-class entity.
--    - `features`         : Added `release_date`, `runtime_mins`, `mpaa_rating`,
--                           `studio_id`. `year` column dropped because
--                           year = YEAR(release_date) would be a transitive FD.
-- **********************************************************************************

CREATE TABLE studios (
    studio_id    INT AUTO_INCREMENT PRIMARY KEY,
    studio_name  VARCHAR(128) NOT NULL UNIQUE,
    country      VARCHAR(64)  NULL,
    founded_year INT          NULL
);

CREATE TABLE people (
    person_id  INT AUTO_INCREMENT PRIMARY KEY,
    full_name  VARCHAR(128) NOT NULL,
    gender     VARCHAR(24)  NULL,
    ethnicity  VARCHAR(48)  NULL,
    dob        DATE         NULL,
    UNIQUE KEY uq_people_name_dob (full_name, dob)
);

CREATE TABLE features (
    feature_id   INT AUTO_INCREMENT PRIMARY KEY,
    title        VARCHAR(255) NOT NULL,
    release_date DATE         NULL,
    type         ENUM('movie','tv_show','miniseries') NOT NULL DEFAULT 'movie',
    runtime_mins INT          NULL,
    mpaa_rating  VARCHAR(8)   NULL,
    studio_id    INT          NULL,
    CONSTRAINT fk_features_studio
        FOREIGN KEY (studio_id) REFERENCES studios(studio_id) ON DELETE SET NULL,
    UNIQUE KEY uq_feature_title_release (title, release_date)
);
CREATE INDEX idx_features_release_date ON features(release_date);

CREATE TABLE feature_work (
    job_id     INT AUTO_INCREMENT PRIMARY KEY,
    feature_id INT NOT NULL,
    person_id  INT NOT NULL,
    job        ENUM('Director','Producer','Screenwriter','Cinematographer',
                    'Editor','Composer','Production Designer','Casting Director',
                    'Other') NOT NULL,
    CONSTRAINT fk_fwork_feature FOREIGN KEY (feature_id) REFERENCES features(feature_id) ON DELETE CASCADE,
    CONSTRAINT fk_fwork_person  FOREIGN KEY (person_id)  REFERENCES people(person_id)   ON DELETE RESTRICT,
    UNIQUE KEY uq_fwork (feature_id, person_id, job)
);

CREATE TABLE feature_role (
    role_id    INT AUTO_INCREMENT PRIMARY KEY,
    feature_id INT          NOT NULL,
    person_id  INT          NOT NULL,
    role_name  VARCHAR(255) NOT NULL,
    CONSTRAINT fk_frole_feature FOREIGN KEY (feature_id) REFERENCES features(feature_id) ON DELETE CASCADE,
    CONSTRAINT fk_frole_person  FOREIGN KEY (person_id)  REFERENCES people(person_id)   ON DELETE RESTRICT
);

CREATE TABLE role_types (
    role_type_id INT AUTO_INCREMENT PRIMARY KEY,
    type_name    VARCHAR(64) NOT NULL UNIQUE
);

CREATE TABLE feature_role_types (
    role_id      INT NOT NULL,
    role_type_id INT NOT NULL,
    PRIMARY KEY (role_id, role_type_id),
    CONSTRAINT fk_frt_role FOREIGN KEY (role_id)      REFERENCES feature_role(role_id) ON DELETE CASCADE,
    CONSTRAINT fk_frt_type FOREIGN KEY (role_type_id) REFERENCES role_types(role_type_id) ON DELETE RESTRICT
);

CREATE TABLE franchises (
    franchise_id INT AUTO_INCREMENT PRIMARY KEY,
    name         VARCHAR(128) NOT NULL UNIQUE,
    studio_id    INT          NULL,
    CONSTRAINT fk_franchise_studio
        FOREIGN KEY (studio_id) REFERENCES studios(studio_id) ON DELETE SET NULL
);

CREATE TABLE franchise_features (
    feature_id       INT NOT NULL,
    franchise_id     INT NOT NULL,
    franchise_number INT NOT NULL,
    PRIMARY KEY (feature_id, franchise_id),
    CONSTRAINT fk_ff_feature   FOREIGN KEY (feature_id)   REFERENCES features(feature_id)     ON DELETE CASCADE,
    CONSTRAINT fk_ff_franchise FOREIGN KEY (franchise_id) REFERENCES franchises(franchise_id) ON DELETE CASCADE
);

CREATE TABLE currencies (
    currency_id     INT AUTO_INCREMENT PRIMARY KEY,
    currency_code   CHAR(3)      NOT NULL UNIQUE,
    currency_name   VARCHAR(64)  NOT NULL,
    currency_symbol VARCHAR(4)   NOT NULL
);

CREATE TABLE financials (
    feature_id   INT NOT NULL,
    revenue_type ENUM('budget','domestic','international') NOT NULL,
    currency_id  INT    NOT NULL,
    amount       BIGINT NOT NULL,
    PRIMARY KEY (feature_id, revenue_type),
    CONSTRAINT fk_fin_feature  FOREIGN KEY (feature_id)  REFERENCES features(feature_id)   ON DELETE CASCADE,
    CONSTRAINT fk_fin_currency FOREIGN KEY (currency_id) REFERENCES currencies(currency_id) ON DELETE RESTRICT,
    CONSTRAINT chk_amount_non_negative CHECK (amount >= 0)
);

CREATE TABLE genre_types (
    genre_id   INT AUTO_INCREMENT PRIMARY KEY,
    genre_name VARCHAR(64) NOT NULL UNIQUE
);

CREATE TABLE feature_genres (
    feature_id INT NOT NULL,
    genre_id   INT NOT NULL,
    relevance  INT NOT NULL DEFAULT 50,
    PRIMARY KEY (feature_id, genre_id),
    CONSTRAINT fk_fg_feature FOREIGN KEY (feature_id) REFERENCES features(feature_id)     ON DELETE CASCADE,
    CONSTRAINT fk_fg_genre   FOREIGN KEY (genre_id)   REFERENCES genre_types(genre_id)    ON DELETE CASCADE,
    CONSTRAINT chk_relevance_range CHECK (relevance BETWEEN 0 AND 100)
);

-- *******************************************************************************
--  SECTION 2 - REVIEW AGGREGATION TABLES (NEW for the RT domain)
--
--  BCNF note:
--    In an earlier draft, `reviews` also carried `scoring_system_id` and
--    `is_top_critic_review`. Both violate BCNF in this schema:
--       - reviews.publication_id -> reviews.scoring_system_id
--         (via publications), but publication_id is NOT a superkey of reviews.
--       - reviews.critic_id -> reviews.is_top_critic_review
--         (via critics.is_top_critic), but critic_id is NOT a superkey either.
--    Both attributes have therefore been REMOVED from `reviews`, the trigger
--    fetches scoring_system_id from `publications` at write time and views /
--    procedures read `is_top_critic` by JOIN to `critics`. The schema is now
--    in BCNF for every non-cached relation.
--
--  Materialised derivations (intentionally retained, NOT BCNF violations
--  in the logical sense because they are caches, not part of the design FDs):
--    - feature_certification     : cached aggregate, trigger-maintained
--    - reviews.normalised_score  : per-row cache of
--          normalise_score(raw_score, lookup(publication_id))
--    - reviews.verdict           : per-row cache of
--          (normalised_score >= 60) ? 'fresh' : 'rotten'
--  A strict BCNF reading would flag both columns because:
--      raw_score                 -> normalised_score  (non-superkey determinant)
--      normalised_score          -> verdict           (non-superkey determinant)
--  I keep them because they are maintained by trg_review_bi at write time and
--  exist purely for read performance, the same caching argument that justifies
--  feature_certification, just at row instead of feature. Dropping
--  either column and computing it on read would be a pure-BCNF alternative;
--  the trade-off is documented in Section 3 of my professional report (nerkar25203069.pdf).
-- **********************************************************************************

CREATE TABLE scoring_systems (
    scoring_system_id INT AUTO_INCREMENT PRIMARY KEY,
    system_name       VARCHAR(32)  NOT NULL UNIQUE,  
    max_raw_value     DECIMAL(6,2) NULL,             
    description       VARCHAR(255) NULL
);

CREATE TABLE publications (
    publication_id    INT AUTO_INCREMENT PRIMARY KEY,
    publication_name  VARCHAR(128) NOT NULL UNIQUE,
    country           VARCHAR(64)  NULL,
    website           VARCHAR(255) NULL,
    scoring_system_id INT          NOT NULL,
    CONSTRAINT fk_pub_scoring FOREIGN KEY (scoring_system_id) REFERENCES scoring_systems(scoring_system_id) ON DELETE RESTRICT
);

CREATE TABLE critics (
    critic_id      INT AUTO_INCREMENT PRIMARY KEY,
    full_name      VARCHAR(128) NOT NULL,
    bio            TEXT         NULL,
    is_top_critic  BOOLEAN      NOT NULL DEFAULT FALSE,
    joined_date    DATE         NULL
);

CREATE TABLE critic_publications (
    critic_id      INT   NOT NULL,
    publication_id INT   NOT NULL,
    start_date     DATE  NOT NULL,
    end_date       DATE  NULL,
    PRIMARY KEY (critic_id, publication_id, start_date),
    CONSTRAINT fk_cp_critic      FOREIGN KEY (critic_id)      REFERENCES critics(critic_id)           ON DELETE CASCADE,
    CONSTRAINT fk_cp_publication FOREIGN KEY (publication_id) REFERENCES publications(publication_id) ON DELETE CASCADE,
    CONSTRAINT chk_cp_dates CHECK (end_date IS NULL OR end_date >= start_date)
);

CREATE TABLE reviews (
    review_id             INT AUTO_INCREMENT PRIMARY KEY,
    critic_id             INT           NOT NULL,
    feature_id            INT           NOT NULL,
    publication_id        INT           NOT NULL,  
    review_date           DATE          NOT NULL,
    raw_score             VARCHAR(16)   NULL,
    normalised_score      INT           NULL,      
    verdict               ENUM('fresh','rotten') NULL,  
    quote                 VARCHAR(500)  NULL,
    full_review_url       VARCHAR(255)  NULL,
    CONSTRAINT fk_rev_critic      FOREIGN KEY (critic_id)      REFERENCES critics(critic_id)           ON DELETE CASCADE,
    CONSTRAINT fk_rev_feature     FOREIGN KEY (feature_id)     REFERENCES features(feature_id)         ON DELETE CASCADE,
    CONSTRAINT fk_rev_publication FOREIGN KEY (publication_id) REFERENCES publications(publication_id) ON DELETE RESTRICT,
    CONSTRAINT chk_norm_score CHECK (normalised_score IS NULL OR normalised_score BETWEEN 0 AND 100)
);
CREATE INDEX idx_reviews_feature ON reviews(feature_id);
CREATE INDEX idx_reviews_critic  ON reviews(critic_id);
CREATE INDEX idx_reviews_date    ON reviews(review_date);


CREATE TABLE audience_reviews (
    audience_review_id INT AUTO_INCREMENT PRIMARY KEY,
    feature_id         INT     NOT NULL,
    rating_0_5         TINYINT NOT NULL,
    review_date        DATE    NOT NULL,
    CONSTRAINT fk_ar_feature FOREIGN KEY (feature_id) REFERENCES features(feature_id) ON DELETE CASCADE,
    CONSTRAINT chk_rating_range CHECK (rating_0_5 BETWEEN 0 AND 5)
);
CREATE INDEX idx_ar_feature ON audience_reviews(feature_id);

CREATE TABLE feature_certification (
    feature_id           INT PRIMARY KEY,
    tomatometer_pct      DECIMAL(5,2) NOT NULL DEFAULT 0,
    audience_score_pct   DECIMAL(5,2) NOT NULL DEFAULT 0,
    critic_count         INT NOT NULL DEFAULT 0,
    top_critic_count     INT NOT NULL DEFAULT 0,
    is_certified_fresh   BOOLEAN NOT NULL DEFAULT FALSE,
    last_recalculated_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    CONSTRAINT fk_fc_feature FOREIGN KEY (feature_id) REFERENCES features(feature_id) ON DELETE CASCADE
);

-- ****************************************************************
--  SECTION 3 - SEED DATA (reference & dimensional tables first)
-- ****************************************************************

-- Currencies ----------------------------------------------------------------
INSERT INTO currencies (currency_id, currency_code, currency_name, currency_symbol) VALUES
  (1, 'USD', 'United States Dollar', '$'),
  (2, 'EUR', 'Euro',                 '€'),
  (3, 'GBP', 'Pound Sterling',       '£');

-- Studios -------------------------------------------------------------------
INSERT INTO studios (studio_id, studio_name, country, founded_year) VALUES
  (1, 'Warner Bros. Pictures',   'USA', 1923),
  (2, 'Universal Pictures',      'USA', 1912),
  (3, 'Walt Disney Studios',     'USA', 1923),
  (4, 'Marvel Studios',          'USA', 1993),
  (5, 'Paramount Pictures',      'USA', 1914),
  (6, 'Focus Features',          'USA', 2002),
  (7, 'A24',                     'USA', 2012),
  (8, 'Neon',                    'USA', 2017);

-- Genre types ---------------------------------------------------------------
INSERT INTO genre_types (genre_id, genre_name) VALUES
  (1,'Action'), (2,'Adventure'), (3,'Animation'), (4,'Biography'),
  (5,'Comedy'), (6,'Crime'),     (7,'Drama'),     (8,'Fantasy'),
  (9,'Historical'), (10,'Horror'), (11,'Mystery'), (12,'Romance'),
  (13,'Science Fiction'), (14,'Superhero'), (15,'Thriller'), (16,'Political');

-- People -----------------------------------------------------------------------
INSERT INTO people (person_id, full_name, gender, ethnicity, dob) VALUES
  ( 1, 'Christopher Nolan',   'Male',   'White',            '1970-07-30'),
  ( 2, 'Leonardo DiCaprio',   'Male',   'White',            '1974-11-11'),
  ( 3, 'Christian Bale',      'Male',   'White',            '1974-01-30'),
  ( 4, 'Heath Ledger',        'Male',   'White',            '1979-04-04'),
  ( 5, 'Cillian Murphy',      'Male',   'White',            '1976-05-25'),
  ( 6, 'Emily Blunt',         'Female', 'White',            '1983-02-23'),
  ( 7, 'Greta Gerwig',        'Female', 'White',            '1983-08-04'),
  ( 8, 'Margot Robbie',       'Female', 'White',            '1990-07-02'),
  ( 9, 'Denis Villeneuve',    'Male',   'White',            '1967-10-03'),
  (10, 'Timothee Chalamet',   'Male',   'White',            '1995-12-27'),
  (11, 'Zendaya',             'Female', 'Mixed',            '1996-09-01'),
  (12, 'Jon Favreau',         'Male',   'White',            '1966-10-19'),
  (13, 'Robert Downey Jr.',   'Male',   'White',            '1965-04-04'),
  (14, 'Anthony Russo',       'Male',   'White',            '1970-02-03'),
  (15, 'Joe Russo',           'Male',   'White',            '1971-07-18'),
  (16, 'Bong Joon-ho',        'Male',   'Asian',            '1969-09-14'),
  (17, 'Song Kang-ho',        'Male',   'Asian',            '1967-01-17'),
  (18, 'Daniels (Kwan/Scheinert)', 'Male', 'Mixed',         NULL),
  (19, 'Michelle Yeoh',       'Female', 'Asian',            '1962-08-06'),
  (20, 'Matt Reeves',         'Male',   'White',            '1966-04-27'),
  (21, 'Robert Pattinson',    'Male',   'White',            '1986-05-13'),
  (22, 'Todd Phillips',       'Male',   'White',            '1970-12-20'),
  (23, 'Joaquin Phoenix',     'Male',   'White',            '1974-10-28'),
  (24, 'Robert Eggers',       'Male',   'White',            '1983-07-07'),
  (25, 'Bill Skarsgard',      'Male',   'White',            '1990-08-09'),
  (26, 'Ridley Scott',        'Male',   'White',            '1937-11-30'),
  (27, 'Russell Crowe',       'Male',   'White',            '1964-04-07'),
  (28, 'Lana Wachowski',      'Female', 'White',            '1965-06-21'),
  (29, 'Keanu Reeves',        'Male',   'Mixed',            '1964-09-02'),
  (30, 'Barry Jenkins',       'Male',   'Black',            '1979-11-19');

-- Features ------------------------------------------------------------------------------------------------
INSERT INTO features (feature_id, title, release_date, type, runtime_mins, mpaa_rating, studio_id) VALUES
  ( 1, 'Inception',                            '2010-07-16', 'movie', 148, 'PG-13', 1),
  ( 2, 'The Dark Knight',                      '2008-07-18', 'movie', 152, 'PG-13', 1),
  ( 3, 'Oppenheimer',                          '2023-07-21', 'movie', 180, 'R',     2),
  ( 4, 'Barbie',                               '2023-07-21', 'movie', 114, 'PG-13', 1),
  ( 5, 'Dune: Part Two',                       '2024-03-01', 'movie', 166, 'PG-13', 1),
  ( 6, 'Iron Man',                             '2008-05-02', 'movie', 126, 'PG-13', 4),
  ( 7, 'Iron Man 2',                           '2010-05-07', 'movie', 124, 'PG-13', 4),
  ( 8, 'Iron Man 3',                           '2013-05-03', 'movie', 130, 'PG-13', 4),
  ( 9, 'Avengers: Endgame',                    '2019-04-26', 'movie', 181, 'PG-13', 4),
  (10, 'Parasite',                             '2019-10-11', 'movie', 132, 'R',     8),
  (11, 'Everything Everywhere All at Once',    '2022-03-25', 'movie', 139, 'R',     7),
  (12, 'The Batman',                           '2022-03-04', 'movie', 176, 'PG-13', 1),
  (13, 'Joker',                                '2019-10-04', 'movie', 122, 'R',     1),
  (14, 'Nosferatu',                            '2024-12-25', 'movie', 132, 'R',     6),
  (15, 'Gladiator',                            '2000-05-05', 'movie', 155, 'R',     2),
  (16, 'Mufasa: The Lion King',                '2024-12-20', 'movie', 118, 'PG',    3),
  (17, 'The Matrix',                           '1999-03-31', 'movie', 136, 'R',     1);

-- Feature crew (feature_work) -----------------------------------------------
INSERT INTO feature_work (feature_id, person_id, job) VALUES
  (1,  1,  'Director'),
  (2,  1,  'Director'),
  (3,  1,  'Director'),
  (4,  7,  'Director'),
  (5,  9,  'Director'),
  (6, 12,  'Director'),
  (9, 14,  'Director'),
  (9, 15,  'Director'),
  (10,16,  'Director'),
  (11,18,  'Director'),
  (12,20,  'Director'),
  (13,22,  'Director'),
  (14,24,  'Director'),
  (15,26,  'Director'),
  (17,28,  'Director');

-- Feature cast (feature_role) -----------------------------------------------
INSERT INTO feature_role (feature_id, person_id, role_name) VALUES
  (1,  2,  'Dom Cobb'),
  (2,  3,  'Bruce Wayne / Batman'),
  (2,  4,  'The Joker'),
  (3,  5,  'J. Robert Oppenheimer'),
  (3,  6,  'Kitty Oppenheimer'),
  (4,  8,  'Barbie'),
  (5, 10,  'Paul Atreides'),
  (5, 11,  'Chani'),
  (6, 13,  'Tony Stark / Iron Man'),
  (7, 13,  'Tony Stark / Iron Man'),
  (8, 13,  'Tony Stark / Iron Man'),
  (9, 13,  'Tony Stark / Iron Man'),
  (10,17,  'Kim Ki-taek'),
  (11,19,  'Evelyn Wang'),
  (12,21,  'Bruce Wayne / Batman'),
  (13,23,  'Arthur Fleck / Joker'),
  (14,25,  'Count Orlok'),
  (15,27,  'Maximus'),
  (17,29,  'Neo');

-- Role type lookup (replaces the old free-text `role_type` table).
INSERT INTO role_types (role_type_id, type_name) VALUES
  (1, 'Lead'),
  (2, 'Supporting'),
  (3, 'Antagonist'),
  (4, 'Cameo');

-- Bridge: each role can have multiple categorisations.
INSERT INTO feature_role_types (role_id, role_type_id) VALUES
  ( 1, 1), ( 2, 1), ( 3, 3),
  ( 4, 1), ( 5, 2), ( 6, 1),
  ( 7, 1), ( 8, 1),
  ( 9, 1), (10, 1), (11, 1), (12, 1),
  (13, 1), (14, 1), (15, 1), (16, 1),
  (17, 3), (18, 1), (19, 1);

-- Franchises ----------------------------------------------------------------
INSERT INTO franchises (franchise_id, name, studio_id) VALUES
  (1, 'Iron Man',        4),
  (2, 'Marvel Cinematic Universe', 4),
  (3, 'The Dark Knight Trilogy',   1),
  (4, 'Dune',            1),
  (5, 'The Matrix',      1),
  (6, 'The Lion King',   3);

INSERT INTO franchise_features (feature_id, franchise_id, franchise_number) VALUES
  (6, 1, 1),  (7, 1, 2),  (8, 1, 3),
  (6, 2, 1),  (7, 2, 3),  (8, 2, 8),  (9, 2, 22),
  (2, 3, 2),
  (5, 4, 2),
  (17,5, 1),
  (16,6, 3);

-- Financials (merged budget/domestic/international) ------------------------
INSERT INTO financials (feature_id, revenue_type, currency_id, amount) VALUES
  (1, 'budget',        1, 160000000),
  (1, 'domestic',      1, 292576195),
  (1, 'international', 1, 543634267),
  (2, 'budget',        1, 185000000),
  (2, 'domestic',      1, 534858444),
  (2, 'international', 1, 469700000),
  (3, 'budget',        1, 100000000),
  (3, 'domestic',      1, 330000000),
  (3, 'international', 1, 646500000),
  (4, 'budget',        1, 145000000),
  (4, 'domestic',      1, 636238421),
  (4, 'international', 1, 811700000),
  (5, 'budget',        1, 190000000),
  (5, 'domestic',      1, 282100000),
  (5, 'international', 1, 432000000),
  (9, 'budget',        1, 356000000),
  (9, 'domestic',      1, 858373000),
  (9, 'international', 1, 1939128000),
  (10,'budget',        1, 11400000),
  (10,'domestic',      1, 53800000),
  (10,'international', 1, 208500000),
  (15,'budget',        1, 103000000),
  (15,'domestic',      1, 187705427),
  (15,'international', 1, 272700000);

-- Feature genres (replaces the denormalised `genres` table) ----------------
INSERT INTO feature_genres (feature_id, genre_id, relevance) VALUES
  (1, 13, 90), (1, 15, 85), (1, 1, 70),
  (2, 14, 95), (2, 1, 90), (2, 6, 80), (2, 7, 75),
  (3, 4, 95), (3, 7, 90), (3, 9, 85), (3, 16, 80),
  (4, 5, 95), (4, 8, 80), (4, 2, 70),
  (5, 13, 95), (5, 2, 90), (5, 7, 75),
  (6, 14, 95), (6, 1, 90), (6, 13, 70),
  (7, 14, 95), (7, 1, 85),
  (8, 14, 95), (8, 1, 85),
  (9, 14, 95), (9, 1, 90), (9, 7, 70),
  (10, 15, 95), (10, 6, 85), (10, 7, 80), (10, 5, 40),
  (11, 8, 90), (11, 5, 85), (11, 7, 80), (11, 13, 75),
  (12, 14, 95), (12, 6, 85), (12, 15, 80),
  (13, 7, 95), (13, 15, 80), (13, 6, 75),
  (14, 10, 95), (14, 15, 80), (14, 8, 60),
  (15, 9, 95), (15, 1, 90), (15, 7, 80),
  (16, 3, 95), (16, 2, 80), (16, 7, 60),
  (17, 13, 95), (17, 1, 90);

-- Scoring systems -----------------------------------------------------------
INSERT INTO scoring_systems (scoring_system_id, system_name, max_raw_value, description) VALUES
  (1, 'five_star',     5,    'Star count out of 5 expressed as "X/5" or "X.5/5".'),
  (2, 'letter_grade',  NULL, 'Academic grade from F up to A+. Converted to an anchored 0-100 scale.'),
  (3, 'percent_100',   100,  'Integer 0-100. Used as-is.'),
  (4, 'binary_thumbs', 1,    'Pure fresh/rotten verdict; maps to 100 or 0.'),
  (5, 'none',          NULL, 'Publication uses no numeric score. Critic supplies normalised value manually.');

-- Publications --------------------------------------------------------------
INSERT INTO publications (publication_id, publication_name, country, website, scoring_system_id) VALUES
  (1, 'The Guardian',         'UK', 'https://www.theguardian.com',   1),
  (2, 'The New York Times',   'US', 'https://www.nytimes.com',       5),
  (3, 'Variety',              'US', 'https://variety.com',           3),
  (4, 'Rolling Stone',        'US', 'https://www.rollingstone.com',  1),
  (5, 'IndieWire',            'US', 'https://www.indiewire.com',     2),
  (6, 'Empire Magazine',      'UK', 'https://www.empireonline.com',  1);

-- Critics -------------------------------------------------------------------
INSERT INTO critics (critic_id, full_name, bio, is_top_critic, joined_date) VALUES
  ( 1, 'Peter Bradshaw',   'Chief film critic at The Guardian since 1999.',    TRUE,  '1999-02-01'),
  ( 2, 'Manohla Dargis',   'Co-chief film critic at The New York Times.',       TRUE,  '2004-04-05'),
  ( 3, 'Owen Gleiberman',  'Chief film critic at Variety.',                     TRUE,  '2016-09-01'),
  ( 4, 'Peter Travers',    'Veteran long-time Rolling Stone critic.',           TRUE,  '1989-01-01'),
  ( 5, 'David Ehrlich',    'Senior film critic at IndieWire.',                  TRUE,  '2015-06-15'),
  ( 6, 'Helen O''Hara',    'Contributing editor at Empire.',                    FALSE, '2010-03-15'),
  ( 7, 'Robbie Collin',    'Film critic. Previously at Empire (2010-2012); currently writes for The Guardian.', FALSE, '2010-01-01'),
  ( 8, 'Clarisse Loughrey','Chief film critic at The Independent (freelance).', FALSE, '2016-01-10'),
  ( 9, 'Keri O''Shea',     'Contributor to niche horror outlets.',              FALSE, '2018-08-01'),
  (10, 'Rene Sanchez',     'Spanish-language critic.',                           FALSE, '2014-05-20'),
  (11, 'Robert Roten',     'Freelance critic and host of Laramie Movie Scope.', FALSE, '1998-11-01'),
  (12, 'Justin Chang',     'Film critic at The Los Angeles Times.',              TRUE,  '2016-09-01');

-- Critic / publication associations. Note critic_id=7 (Robbie Collin) has TWO
-- rows: an earlier Empire stint that ended, then his current Guardian role.
-- This demonstrates why the M:N bridge exists rather than a critic.publication_id
-- FK on the critics table, a critic's history must be retained, not overwritten.
INSERT INTO critic_publications (critic_id, publication_id, start_date, end_date) VALUES
  ( 1, 1, '1999-02-01', NULL),
  ( 2, 2, '2004-04-05', NULL),
  ( 3, 3, '2016-09-01', NULL),
  ( 4, 4, '1989-01-01', NULL),
  ( 5, 5, '2015-06-15', NULL),
  ( 6, 6, '2010-03-15', NULL),
  ( 7, 6, '2010-01-01', '2012-06-30'),   
  ( 7, 1, '2012-07-01', NULL),          
  ( 8, 3, '2016-01-10', NULL),
  ( 9, 5, '2018-08-01', NULL),
  (10, 2, '2014-05-20', NULL),
  (11, 4, '1998-11-01', NULL),
  (12, 3, '2016-09-01', NULL);



-- ***************************************************************************************
--  SECTION 4 - PROCEDURAL ELEMENTS
--
--  Total procedural elements:   10
--    1) FUNCTION   normalise_score        - canonicalise heterogeneous scores
--    2) PROCEDURE  sp_certify_feature        - policy engine for certification
--
--    Reviews-table triggers (full INSERT/UPDATE/DELETE coverage):
--    3) TRIGGER    trg_review_bi             - BEFORE INSERT: reject duplicates,
--                                               auto-fill normalised_score + verdict
--    4) TRIGGER    trg_review_bu             - BEFORE UPDATE: recompute
--                                               normalised_score + verdict when
--                                               raw_score or publication changes
--    5) TRIGGER    trg_review_ai_recalculate      - AFTER INSERT  -> sp_certify_feature
--    6) TRIGGER    trg_review_au_recalculate      - AFTER UPDATE  -> recertify NEW
--    7) TRIGGER    trg_review_ad_recalculate      - AFTER DELETE  -> sp_certify_feature
--
--    Audience-reviews triggers (mirrored coverage: any write refreshes cache):
--    8) TRIGGER    trg_ar_ai_recalculate          - AFTER INSERT  -> audience score
--    9) TRIGGER    trg_ar_au_recalculate          - AFTER UPDATE  
--   10) TRIGGER    trg_ar_ad_recalculate          - AFTER DELETE  -> audience score
-- ***************************************************************************************

DELIMITER $$

-- (1) Function: normalise a critic's raw score into a canonical 0-100 integer.
CREATE FUNCTION normalise_score(p_raw_score VARCHAR(16), p_scoring_system_id INT)
RETURNS INT
READS SQL DATA
DETERMINISTIC
BEGIN
    DECLARE v_system_name VARCHAR(32);
    DECLARE v_max         DECIMAL(6,2);
    DECLARE v_num         DECIMAL(6,2);
    DECLARE v_result      INT DEFAULT NULL;

    SELECT system_name, max_raw_value
      INTO v_system_name, v_max
      FROM scoring_systems
     WHERE scoring_system_id = p_scoring_system_id;

    IF p_raw_score IS NULL OR v_system_name IS NULL THEN
        RETURN NULL;
    END IF;

    IF v_system_name = 'five_star' THEN
        SET v_num = CAST(SUBSTRING_INDEX(p_raw_score, '/', 1) AS DECIMAL(6,2));
        SET v_result = ROUND((v_num / 5) * 100);

    ELSEIF v_system_name = 'percent_100' THEN
        SET v_result = LEAST(100, GREATEST(0, CAST(p_raw_score AS UNSIGNED)));

    ELSEIF v_system_name = 'binary_thumbs' THEN
        SET v_result = CASE
            WHEN UPPER(p_raw_score) IN ('UP','THUMBS_UP','FRESH','Y','1') THEN 100
            ELSE 0
        END;

    ELSEIF v_system_name = 'letter_grade' THEN
        SET v_result = CASE UPPER(TRIM(p_raw_score))
            WHEN 'A+' THEN 100  WHEN 'A' THEN 95  WHEN 'A-' THEN 90
            WHEN 'B+' THEN 85   WHEN 'B' THEN 80  WHEN 'B-' THEN 75
            WHEN 'C+' THEN 55   WHEN 'C' THEN 50  WHEN 'C-' THEN 45
            WHEN 'D+' THEN 35   WHEN 'D' THEN 30  WHEN 'D-' THEN 25
            WHEN 'F'  THEN 10
            ELSE NULL
        END;

    ELSEIF v_system_name = 'none' THEN
        -- critic must supply an already-normalised integer 0-100
        SET v_result = LEAST(100, GREATEST(0, CAST(p_raw_score AS UNSIGNED)));
    END IF;

    RETURN v_result;
END$$


-- (2) Procedure: apply the certification policy for one feature.
--     Policy (custom rigorous variant):
--       Certified Fresh  : tomatometer_pct >= 65 AND critic_count >= 5
--       Fresh            : tomatometer_pct >= 60 (otherwise)
--       Rotten           : tomatometer_pct <  60
--     Also recomputes audience_score_pct from audience_reviews.
CREATE PROCEDURE sp_certify_feature(IN p_feature_id INT)
BEGIN
    DECLARE v_critic_count      INT          DEFAULT 0;
    DECLARE v_fresh_count       INT          DEFAULT 0;
    DECLARE v_top_critic_count  INT          DEFAULT 0;
    DECLARE view_tomatometer       DECIMAL(5,2) DEFAULT 0;
    DECLARE v_audience_count    INT          DEFAULT 0;
    DECLARE v_audience_avg      DECIMAL(5,2) DEFAULT 0;
    DECLARE v_audience_pct      DECIMAL(5,2) DEFAULT 0;
    DECLARE v_certified         BOOLEAN      DEFAULT FALSE;

    -- BCNF-safe: is_top_critic is read from `critics` via JOIN, not stored on reviews.
    SELECT COUNT(*),
           COALESCE(SUM(CASE WHEN r.verdict = 'fresh' THEN 1 ELSE 0 END), 0),
           COALESCE(SUM(CASE WHEN c.is_top_critic = TRUE THEN 1 ELSE 0 END), 0)
      INTO v_critic_count, v_fresh_count, v_top_critic_count
      FROM reviews r
      JOIN critics c ON c.critic_id = r.critic_id
     WHERE r.feature_id = p_feature_id;

    IF v_critic_count > 0 THEN
        SET view_tomatometer = ROUND((v_fresh_count * 100.0) / v_critic_count, 2);
    END IF;

    SELECT COUNT(*), COALESCE(AVG(rating_0_5), 0)
      INTO v_audience_count, v_audience_avg
      FROM audience_reviews
     WHERE feature_id = p_feature_id;

    IF v_audience_count > 0 THEN
        SET v_audience_pct = ROUND(v_audience_avg * 20, 2);
    END IF;

    IF v_critic_count >= 5 AND view_tomatometer >= 65 THEN
        SET v_certified = TRUE;
    END IF;

    INSERT INTO feature_certification
        (feature_id, tomatometer_pct, audience_score_pct,
         critic_count, top_critic_count, is_certified_fresh)
    VALUES
        (p_feature_id, view_tomatometer, v_audience_pct,
         v_critic_count, v_top_critic_count, v_certified)
    ON DUPLICATE KEY UPDATE
        tomatometer_pct    = view_tomatometer,
        audience_score_pct = v_audience_pct,
        critic_count       = v_critic_count,
        top_critic_count   = v_top_critic_count,
        is_certified_fresh = v_certified;
END$$


-- (3) BEFORE INSERT trigger on reviews.
--     (a) Blocks a critic re-reviewing a feature they have already reviewed.
--     (b) Looks up the publication's scoring_system_id (BCNF-safe: that column
--         is not stored on reviews) and uses it to populate normalised_score
--         and verdict when the caller leaves them NULL.
CREATE TRIGGER trg_review_bi
BEFORE INSERT ON reviews
FOR EACH ROW
BEGIN
    DECLARE v_existing            INT DEFAULT 0;
    DECLARE v_scoring_system_id   INT;

    SELECT COUNT(*) INTO v_existing
      FROM reviews
     WHERE critic_id = NEW.critic_id
       AND feature_id = NEW.feature_id;

    IF v_existing > 0 THEN
        SIGNAL SQLSTATE '45000'
          SET MESSAGE_TEXT = 'Duplicate review: this critic has already reviewed this feature.';
    END IF;

    SELECT scoring_system_id INTO v_scoring_system_id
      FROM publications
     WHERE publication_id = NEW.publication_id;

    IF NEW.normalised_score IS NULL AND NEW.raw_score IS NOT NULL THEN
        SET NEW.normalised_score = normalise_score(NEW.raw_score, v_scoring_system_id);
    END IF;

    IF NEW.verdict IS NULL AND NEW.normalised_score IS NOT NULL THEN
        SET NEW.verdict = IF(NEW.normalised_score >= 60, 'fresh', 'rotten');
    END IF;
END$$


-- (4) BEFORE UPDATE on reviews: mirror of trg_review_bi but scoped to UPDATE
--     semantics. Recomputes normalised_score when the source inputs (raw_score
--     or publication_id, which selects the scoring system) change, then keeps
--     verdict in lockstep with the resulting score. NULL-safe <=> is used
--     throughout so NULL -> value or value -> NULL is correctly detected
--
--     I deliberately do NOT re-run the duplicate-review check here: an
--     UPDATE that does not change (critic_id, feature_id) cannot introduce
--     a new collision and one that does is effectively a re-review, which
--     the BEFORE INSERT policy already allows by design.
CREATE TRIGGER trg_review_bu
BEFORE UPDATE ON reviews
FOR EACH ROW
BEGIN
    DECLARE v_scoring_system_id INT;

    IF NOT (NEW.raw_score      <=> OLD.raw_score)
       OR NOT (NEW.publication_id <=> OLD.publication_id) THEN
        SELECT scoring_system_id INTO v_scoring_system_id
          FROM publications
         WHERE publication_id = NEW.publication_id;
        SET NEW.normalised_score = normalise_score(NEW.raw_score, v_scoring_system_id);
    END IF;

    IF NOT (NEW.normalised_score <=> OLD.normalised_score) THEN
        SET NEW.verdict = CASE
            WHEN NEW.normalised_score IS NULL THEN NULL
            WHEN NEW.normalised_score >= 60   THEN 'fresh'
            ELSE 'rotten'
        END;
    END IF;
END$$


-- (5) AFTER INSERT on reviews: recalculate certification for the affected feature.
CREATE TRIGGER trg_review_ai_recalculate
AFTER INSERT ON reviews
FOR EACH ROW
BEGIN
    CALL sp_certify_feature(NEW.feature_id);
END$$


-- (6) AFTER UPDATE on reviews
CREATE TRIGGER trg_review_au_recalculate
AFTER UPDATE ON reviews
FOR EACH ROW
BEGIN
    CALL sp_certify_feature(NEW.feature_id);
    IF NEW.feature_id <> OLD.feature_id THEN
        CALL sp_certify_feature(OLD.feature_id);
    END IF;
END$$


-- (7) AFTER DELETE on reviews: recalculate certification for the affected feature.
CREATE TRIGGER trg_review_ad_recalculate
AFTER DELETE ON reviews
FOR EACH ROW
BEGIN
    CALL sp_certify_feature(OLD.feature_id);
END$$


-- (8) AFTER INSERT on audience_reviews: refresh the audience score.
CREATE TRIGGER trg_ar_ai_recalculate
AFTER INSERT ON audience_reviews
FOR EACH ROW
BEGIN
    CALL sp_certify_feature(NEW.feature_id);
END$$


-- (9) AFTER UPDATE on audience_reviews: same cross-feature concern as (6).
CREATE TRIGGER trg_ar_au_recalculate
AFTER UPDATE ON audience_reviews
FOR EACH ROW
BEGIN
    CALL sp_certify_feature(NEW.feature_id);
    IF NEW.feature_id <> OLD.feature_id THEN
        CALL sp_certify_feature(OLD.feature_id);
    END IF;
END$$


-- (10) AFTER DELETE on audience_reviews: completes the INSERT/UPDATE/DELETE
--      coverage for audience writes so the audience score cache never drifts.
CREATE TRIGGER trg_ar_ad_recalculate
AFTER DELETE ON audience_reviews
FOR EACH ROW
BEGIN
    CALL sp_certify_feature(OLD.feature_id);
END$$

DELIMITER ;

-- *********************************************************************************
--  SECTION 5 - TRANSACTIONAL SEED DATA
--
--  Reviews and audience_reviews are loaded AFTER the triggers exist, so that
--  each INSERT fires trg_review_bi (to auto-normalise) and trg_review_ai_recalculate
--  (to refresh feature_certification). No manual CALL sp_certify_feature(...)
--  is needed after this block.
-- *********************************************************************************

-- Reviews --------------------------------------------------------------------
-- 5-10 reviews per feature. The column list intentionally omits
-- `scoring_system_id` (fetched from publications by trg_review_bi) and
-- `is_top_critic_review` (read via JOIN to critics.is_top_critic) so that the
-- schema is BCNF-compliant. `normalised_score` and `verdict` are left NULL so
-- the BEFORE INSERT trigger fills them.

-- Inception (1)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1,  1, 1, '2010-07-15', '5/5',  'A dizzying, thrilling trip into the architecture of the mind.'),
  ( 2,  1, 2, '2010-07-14', '85',   'Christopher Nolan pushes mainstream cinema into unusually cerebral territory.'),
  ( 3,  1, 3, '2010-07-15', '92',   'An action blockbuster that engages the intellect.'),
  ( 4,  1, 4, '2010-07-15', '5/5',  'Flat-out the most exciting movie of the summer.'),
  ( 5,  1, 5, '2010-07-15', 'A',    'A stunning visual achievement with genuine emotional heft.'),
  ( 6,  1, 6, '2010-07-16', '5/5',  'A breathtaking feat of cinematic engineering.'),
  ( 7,  1, 1, '2010-07-17', '2/5',  'Impressive machinery, but the emotion feels locked outside.');

-- The Dark Knight (2)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1,  2, 1, '2008-07-21', '5/5',  'Heath Ledger owns the screen as the Joker.'),
  ( 2,  2, 2, '2008-07-17', '90',   'A dark, resonant parable about terror.'),
  ( 3,  2, 3, '2008-07-16', '96',   'One of the finest superhero movies ever made.'),
  ( 4,  2, 4, '2008-07-16', '5/5',  'A haunting, operatic crime epic.'),
  ( 5,  2, 5, '2008-07-16', 'A',    'Genre-redefining.'),
  ( 6,  2, 6, '2008-07-22', '5/5',  'An astonishing sequel that outdoes the original.'),
  ( 8,  2, 3, '2008-07-16', '58',   'Overlong and self-serious; Ledger''s performance outpaces the film.');

-- Oppenheimer (3)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1,  3, 1, '2023-07-19', '5/5',  'A brooding, formally adventurous biopic.'),
  ( 2,  3, 2, '2023-07-19', '88',   'Nolan wrings dread out of every frame.'),
  ( 3,  3, 3, '2023-07-19', '90',   'Murphy is devastating as the tortured physicist.'),
  ( 4,  3, 4, '2023-07-19', '4.5/5','A film that looks straight at the abyss.'),
  ( 5,  3, 5, '2023-07-18', 'A',    'Overwhelming, propulsive and wholly cinematic.'),
  (12,  3, 3, '2023-07-20', '89',   'An unsettling journey into moral compromise.'),
  ( 7,  3, 1, '2023-07-21', '2/5',  'Grandiose and humourless; Nolan''s restraint smothers the drama.');

-- Barbie (4)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1,  4, 1, '2023-07-19', '4/5',  'A plastic fantastic romp with surprising bite.'),
  ( 2,  4, 2, '2023-07-18', '82',   'Gerwig sneaks genuine ideas into a toy commercial.'),
  ( 3,  4, 3, '2023-07-19', '81',   'Robbie is magnetic and the jokes land.'),
  ( 4,  4, 4, '2023-07-19', '4/5',  'Daring, ridiculous and moving in equal measure.'),
  ( 5,  4, 5, '2023-07-19', 'A-',   'An inventive feminist fable in pink.'),
  ( 6,  4, 6, '2023-07-20', '4/5',  'Sharp and self-aware.'),
  ( 8,  4, 3, '2023-07-20', '55',   'More corporate commercial than satire; the ideas never quite land.');

-- Dune: Part Two (5)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1,  5, 1, '2024-02-27', '5/5',  'Massively ambitious and visually staggering.'),
  ( 2,  5, 2, '2024-02-28', '92',   'Villeneuve upgrades his own spectacle.'),
  ( 3,  5, 3, '2024-02-28', '94',   'A bigger, better, stranger sequel.'),
  ( 4,  5, 4, '2024-02-28', '4.5/5','Worthy of its gargantuan scale.'),
  ( 5,  5, 5, '2024-02-28', 'A',    'Among the great modern science-fiction epics.'),
  ( 6,  5, 6, '2024-02-29', '5/5',  'Jaw-dropping.'),
  ( 7,  5, 1, '2024-03-01', '2/5',  'Technically jaw-dropping, but the characters get lost in the sand.');

-- Iron Man (6)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1,  6, 1, '2008-04-30', '4/5',  'A charismatic, funny superhero origin.'),
  ( 2,  6, 2, '2008-05-01', '80',   'Downey Jr. makes the whole thing sing.'),
  ( 3,  6, 3, '2008-05-01', '85',   'A template for the modern superhero film.'),
  ( 4,  6, 4, '2008-05-01', '4/5',  'Iron Man has wit to spare.'),
  ( 5,  6, 5, '2008-05-01', 'A-',   'A hoot.'),
  ( 6,  6, 6, '2008-05-02', '2.5/5','Quippy but disposable; a franchise engine disguised as a film.');

-- Iron Man 2 (7)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1,  7, 1, '2010-04-30', '3/5',  'The sequel chokes on its franchise homework.'),
  ( 2,  7, 2, '2010-05-01', '55',   'Fun in spots, cluttered throughout.'),
  ( 3,  7, 3, '2010-05-01', '57',   'Diminishing returns.'),
  ( 4,  7, 4, '2010-05-03', '3/5',  'Busy and bloated.'),
  ( 5,  7, 5, '2010-05-01', 'C+',   'Too much table-setting.'),
  ( 6,  7, 6, '2010-05-06', '3/5',  'Enjoyable but slight.');

-- Iron Man 3 (8)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1,  8, 1, '2013-04-25', '4/5',  'Shane Black brings fresh snap to the saga.'),
  ( 2,  8, 2, '2013-04-30', '78',   'The series finds its voice again.'),
  ( 3,  8, 3, '2013-05-01', '80',   'A witty reset.'),
  ( 4,  8, 4, '2013-05-02', '2.5/5','Clever jokes can''t hide the franchise exhaustion.'),
  ( 5,  8, 5, '2013-05-02', 'B+',   'A pleasing course correction.');

-- Avengers: Endgame (9)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1,  9, 1, '2019-04-24', '4/5',  'A grand, moving wrap-up to a decade of storytelling.'),
  ( 2,  9, 2, '2019-04-24', '82',   'An impressive act of payoff.'),
  ( 3,  9, 3, '2019-04-23', '86',   'A fitting finale.'),
  ( 4,  9, 4, '2019-04-24', '4/5',  'Satisfying, emotional, epic.'),
  ( 5,  9, 5, '2019-04-24', 'A-',   'A thrilling culmination.'),
  ( 6,  9, 6, '2019-04-25', '5/5',  'Triumphant.'),
  ( 8,  9, 3, '2019-04-25', '55',   'Three hours of fan service masquerading as catharsis.');

-- Parasite (10)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1, 10, 1, '2019-05-22', '5/5',  'A brilliantly controlled class satire turned thriller.'),
  ( 2, 10, 2, '2019-10-10', '94',   'Bong Joon-ho''s masterpiece.'),
  ( 3, 10, 3, '2019-10-10', '96',   'A stunning genre-hopping study of inequality.'),
  ( 4, 10, 4, '2019-10-11', '5/5',  'Devastating, hilarious and heartbreaking.'),
  ( 5, 10, 5, '2019-10-11', 'A',    'As close to perfect as cinema gets.'),
  ( 6, 10, 6, '2019-10-12', '5/5',  'Staggering.'),
  ( 7, 10, 1, '2019-10-12', '2.5/5','Clever but fatally tidy; the metaphor does the work the characters should.'),
  (12, 10, 3, '2019-10-10', '95',   'Masterful tonal control.');

-- Everything Everywhere All at Once (11)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1, 11, 1, '2022-05-12', '5/5',  'A glorious, anarchic love letter to cinema.'),
  ( 2, 11, 2, '2022-03-24', '88',   'Wildly inventive and genuinely moving.'),
  ( 3, 11, 3, '2022-03-24', '90',   'A gonzo multiverse of joy and heartbreak.'),
  ( 4, 11, 4, '2022-03-24', '4.5/5','A triumph.'),
  ( 5, 11, 5, '2022-03-24', 'A',    'Singular, exuberant filmmaking.'),
  ( 6, 11, 6, '2022-05-13', '5/5',  'Unlike anything you''ve seen.'),
  ( 8, 11, 3, '2022-03-25', '55',   'Maximalism masquerading as meaning; exhausting rather than transcendent.');

-- The Batman (12)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1, 12, 1, '2022-02-28', '4/5',  'A gloomy, absorbing detective story.'),
  ( 2, 12, 2, '2022-02-28', '78',   'Pattinson broods magnificently.'),
  ( 3, 12, 3, '2022-02-28', '82',   'Noirish and nasty in the best way.'),
  ( 4, 12, 4, '2022-03-01', '4/5',  'Takes the character somewhere new.'),
  ( 5, 12, 5, '2022-02-28', 'A-',   'A slow-burn triumph.'),
  ( 6, 12, 6, '2022-03-03', '2/5',  'Atmosphere without propulsion; three hours of brooding in search of a film.');

-- Joker (13)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1, 13, 1, '2019-10-02', '2/5',  'Irresponsible, if arresting.'),
  ( 2, 13, 2, '2019-10-01', '45',   'Skin-deep provocation.'),
  ( 3, 13, 3, '2019-10-01', '68',   'Phoenix is remarkable inside a shaky film.'),
  ( 4, 13, 4, '2019-10-02', '3/5',  'An uneasy character study.'),
  ( 5, 13, 5, '2019-10-02', 'B-',   'Phoenix saves the day.'),
  ( 6, 13, 6, '2019-10-03', '4/5',  'Powerful, if heavy-handed.'),
  ( 7, 13, 1, '2019-10-03', '2/5',  'A film at war with itself.');

-- Nosferatu (14)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1, 14, 1, '2024-12-23', '4/5',  'A feverish, committed remake.'),
  ( 2, 14, 2, '2024-12-24', '75',   'Eggers delivers unnerving, baroque horror.'),
  ( 3, 14, 3, '2024-12-24', '80',   'A ravishing homage to the 1922 classic.'),
  ( 4, 14, 4, '2024-12-24', '4/5',  'Luxuriates in dread.'),
  ( 5, 14, 5, '2024-12-24', 'B+',   'Impeccably mounted.'),
  ( 9, 14, 5, '2024-12-25', 'C-',   'Ripples of laughter ran through my screening. Not the tone Eggers intended.'),
  (11, 14, 4, '2024-12-26', '3/5',  'A celebration of excess that still thrills.'),
  (10, 14, 2, '2024-12-26', '80',   'A ravishing homage with powerful performances.');

-- Gladiator (15)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1, 15, 1, '2000-05-12', '4/5',  'Scott restores the sword-and-sandal epic.'),
  ( 2, 15, 2, '2000-05-05', '75',   'Ferocious and grand.'),
  ( 3, 15, 3, '2000-05-05', '78',   'Crowe is fantastic.'),
  ( 4, 15, 4, '2000-05-05', '4/5',  'A brute of a movie.'),
  ( 5, 15, 5, '2000-05-05', 'A-',   'Rip-roaring.'),
  ( 6, 15, 6, '2000-05-12', '2.5/5','Handsome but hollow; the spectacle can''t mask a thin story.');

-- Mufasa: The Lion King (16)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1, 16, 1, '2024-12-19', '2/5',  'A prequel nobody was really asking for.'),
  ( 2, 16, 2, '2024-12-19', '50',   'Handsome to look at, dull to watch.'),
  ( 3, 16, 3, '2024-12-19', '55',   'Photoreal, emotion-lite.'),
  ( 4, 16, 4, '2024-12-20', '2.5/5','Glossy but inert.'),
  ( 5, 16, 5, '2024-12-19', 'C',    'Elegant visuals, rote story.'),
  ( 6, 16, 6, '2024-12-20', '3/5',  'Fine for kids, thin for anyone else.');

-- The Matrix (17)
INSERT INTO reviews (critic_id, feature_id, publication_id, review_date, raw_score, quote) VALUES
  ( 1, 17, 1, '1999-06-10', '5/5',  'A mind-expanding technical marvel.'),
  ( 2, 17, 2, '1999-03-31', '88',   'A thrilling, audacious debut.'),
  ( 3, 17, 3, '1999-03-30', '90',   'Reinvents the action movie.'),
  ( 4, 17, 4, '1999-04-01', '5/5',  'Cyberpunk comes blazingly alive.'),
  ( 5, 17, 5, '1999-04-01', 'C+',   'Stylish but chilly; the philosophy plays shallower than the leather suggests.');

-- Audience reviews (minimal: feature_id + rating_0_5 + review_date) ----------
INSERT INTO audience_reviews (feature_id, rating_0_5, review_date) VALUES
  -- Inception: strong audience
  (1,5,'2010-07-18'),(1,5,'2010-07-19'),(1,4,'2010-07-20'),(1,5,'2010-07-25'),(1,4,'2010-08-01'),
  -- The Dark Knight: all-time favourite
  (2,5,'2008-07-20'),(2,5,'2008-07-22'),(2,5,'2008-07-25'),(2,4,'2008-08-01'),(2,5,'2008-08-15'),
  -- Oppenheimer
  (3,4,'2023-07-22'),(3,5,'2023-07-24'),(3,4,'2023-07-28'),(3,3,'2023-08-02'),(3,5,'2023-08-05'),
  -- Barbie: divisive
  (4,3,'2023-07-22'),(4,5,'2023-07-23'),(4,2,'2023-07-25'),(4,4,'2023-07-29'),(4,3,'2023-08-05'),
  -- Dune 2
  (5,5,'2024-03-02'),(5,5,'2024-03-03'),(5,4,'2024-03-05'),(5,5,'2024-03-10'),(5,4,'2024-03-15'),
  -- Iron Man
  (6,5,'2008-05-05'),(6,4,'2008-05-07'),(6,5,'2008-05-12'),(6,4,'2008-05-20'),
  -- Iron Man 2: lukewarm
  (7,3,'2010-05-10'),(7,4,'2010-05-14'),(7,2,'2010-05-20'),(7,3,'2010-06-01'),
  -- Iron Man 3: mixed, slight audience preference
  (8,3,'2013-05-06'),(8,4,'2013-05-09'),(8,3,'2013-05-15'),(8,4,'2013-05-25'),
  -- Avengers Endgame: rapturous audience
  (9,5,'2019-04-28'),(9,5,'2019-04-29'),(9,5,'2019-05-01'),(9,5,'2019-05-05'),(9,4,'2019-05-10'),
  -- Parasite
  (10,5,'2019-10-15'),(10,5,'2019-10-18'),(10,4,'2019-10-22'),(10,5,'2019-11-01'),
  -- EEAAO
  (11,5,'2022-04-01'),(11,4,'2022-04-03'),(11,5,'2022-04-10'),(11,4,'2022-04-15'),
  -- The Batman
  (12,4,'2022-03-06'),(12,5,'2022-03-08'),(12,4,'2022-03-12'),(12,3,'2022-03-20'),
  -- Joker: audience loved it despite mixed critics - large gap
  (13,5,'2019-10-05'),(13,5,'2019-10-07'),(13,5,'2019-10-10'),(13,4,'2019-10-20'),(13,5,'2019-11-01'),
  -- Nosferatu
  (14,4,'2024-12-27'),(14,3,'2024-12-28'),(14,4,'2024-12-30'),(14,5,'2025-01-02'),
  -- Gladiator
  (15,5,'2000-05-15'),(15,5,'2000-05-20'),(15,4,'2000-06-01'),(15,5,'2000-06-15'),
  -- Mufasa: audience warmer than critics
  (16,4,'2024-12-23'),(16,4,'2024-12-25'),(16,5,'2024-12-28'),(16,3,'2025-01-05'),
  -- The Matrix
  (17,5,'1999-04-05'),(17,5,'1999-04-10'),(17,5,'1999-05-01'),(17,4,'1999-06-01');



-- **********************************************************************************
--  SECTION 6 - VIEWS
--
--  Total views: 4
--    view_tomatometer              - per-feature aggregate + certification label
--    view_top_critic_panel         - Top Critics tab (authoritative review feed)
--    view_audience_vs_critic_gap   - controversial / divisive films
--    view_trending_new_releases    - homepage carousel (recent + reviewed)
-- **********************************************************************************

-- (V1) view_tomatometer: per-feature aggregate + certification label.
--      BCNF-safe: is_top_critic is read via JOIN to critics (not duplicated on reviews).
CREATE OR REPLACE VIEW view_tomatometer AS
SELECT
    f.feature_id,
    f.title,
    f.release_date,
    f.type,
    COUNT(r.review_id)                                                   AS critic_count,
    COALESCE(SUM(CASE WHEN r.verdict = 'fresh' THEN 1 ELSE 0 END), 0)    AS fresh_count,
    COALESCE(SUM(CASE WHEN c.is_top_critic THEN 1 ELSE 0 END), 0)        AS top_critic_count,
    ROUND(
        COALESCE(AVG(CASE WHEN r.verdict = 'fresh' THEN 100.0 ELSE 0 END), 0),
        2
    ) AS tomatometer_pct,
    CASE
        WHEN COUNT(r.review_id) >= 5
         AND AVG(CASE WHEN r.verdict = 'fresh' THEN 100.0 ELSE 0 END) >= 65
             THEN 'Certified Fresh'
        WHEN AVG(CASE WHEN r.verdict = 'fresh' THEN 100.0 ELSE 0 END) >= 60
             THEN 'Fresh'
        WHEN COUNT(r.review_id) = 0
             THEN 'Unrated'
        ELSE      'Rotten'
    END AS certification
FROM features f
LEFT JOIN reviews r ON r.feature_id = f.feature_id
LEFT JOIN critics c ON c.critic_id  = r.critic_id
GROUP BY f.feature_id, f.title, f.release_date, f.type;


-- (V2) view_top_critic_panel: only reviews authored by top critics.
--      BCNF-safe: top-critic status lives on `critics.is_top_critic` only.
CREATE OR REPLACE VIEW view_top_critic_panel AS
SELECT
    f.feature_id,
    f.title,
    f.release_date,
    c.critic_id,
    c.full_name AS critic_name,
    p.publication_name,
    r.review_date,
    r.raw_score,
    r.normalised_score,
    r.verdict,
    r.quote
FROM reviews r
JOIN features f ON f.feature_id = r.feature_id
JOIN critics  c ON c.critic_id  = r.critic_id
JOIN publications p ON p.publication_id = r.publication_id
WHERE c.is_top_critic = TRUE;


-- (V3) view_audience_vs_critic_gap: surfaces features where critic and public diverge.
CREATE OR REPLACE VIEW view_audience_vs_critic_gap AS
SELECT
    f.feature_id,
    f.title,
    f.release_date,
    fc.tomatometer_pct,
    fc.audience_score_pct,
    ROUND(fc.audience_score_pct - fc.tomatometer_pct, 2) AS signed_gap,
    ROUND(ABS(fc.audience_score_pct - fc.tomatometer_pct), 2) AS abs_gap,
    fc.critic_count
FROM features f
JOIN feature_certification fc ON fc.feature_id = f.feature_id
WHERE fc.critic_count >= 3;


-- (V4) view_trending_new_releases: recent releases ranked by review volume.
--      "Now" is anchored to the latest review_date in the dataset rather than
--      CURDATE(), so the view stays demonstrative as time passes.
--
--      DATASET LIMITATION: the seed data holds only three titles released
--      within 12 months of the dataset's "now" (Nosferatu and Mufasa in
--      Dec 2024, Dune: Part Two in Mar 2024). A real RT deployment would
--      use a 30-90 day window, but on this demo corpus that returns only
--      three rows. The window is therefore set to 365 days so the view is
--      usefully populated; to see the production-style 90-day behaviour,
--      `INTERVAL 365 DAY` to `INTERVAL 90 DAY` can be made below.
CREATE OR REPLACE VIEW view_trending_new_releases AS
WITH dataset_now AS (
    SELECT COALESCE(MAX(review_date), CURDATE()) AS ref_date FROM reviews
)
SELECT
    f.feature_id,
    f.title,
    f.release_date,
    COUNT(r.review_id) AS review_count,
    COALESCE(fc.tomatometer_pct, 0) AS tomatometer_pct,
    COALESCE(fc.is_certified_fresh, FALSE) AS is_certified_fresh
FROM features f
LEFT JOIN reviews r  ON r.feature_id  = f.feature_id
LEFT JOIN feature_certification fc ON fc.feature_id = f.feature_id
CROSS JOIN dataset_now dn
WHERE f.release_date >= DATE_SUB(dn.ref_date, INTERVAL 365 DAY)
GROUP BY f.feature_id, f.title, f.release_date, fc.tomatometer_pct, fc.is_certified_fresh
ORDER BY review_count DESC, f.release_date DESC;



-- ****************************************************************************
--  SECTION 7 - EXAMPLE QUERIES (demonstrations of business value)
-- ****************************************************************************


-- Q1. Critic activity profile: per critic, total reviews written, fresh-verdict
--     rate, top-critic flag and current outlet. Drives the Critic Directory page
--     and editorial decisions about Top Critic designation. Joins reviews,
--     critics and critic_publications; the LEFT JOIN to critic_publications
--     with end_date IS NULL surfaces only each critic's CURRENT employer.
SELECT c.full_name AS critic,
       p.publication_name AS current_outlet,
       c.is_top_critic,
       COUNT(r.review_id) AS reviews_written,
       SUM(CASE WHEN r.verdict = 'fresh' THEN 1 ELSE 0 END) AS fresh_count,
       ROUND(100.0 * SUM(CASE WHEN r.verdict = 'fresh' THEN 1 ELSE 0 END)
                   / COUNT(r.review_id), 2) AS fresh_rate_pct,
       MIN(r.review_date) AS first_review,
       MAX(r.review_date) AS latest_review
  FROM critics c
  JOIN reviews r              ON r.critic_id = c.critic_id
  LEFT JOIN critic_publications cp
         ON cp.critic_id = c.critic_id AND cp.end_date IS NULL
  LEFT JOIN publications p    ON p.publication_id = cp.publication_id
 GROUP BY c.critic_id, c.full_name, p.publication_name, c.is_top_critic
HAVING COUNT(r.review_id) >= 5
 ORDER BY c.is_top_critic DESC, fresh_rate_pct DESC, reviews_written DESC;



-- Q2. Per-publication "disagreement index": average absolute distance between
--     a publication's normalised scores and the feature's overall tomatometer.
--     Large values flag contrarian outlets - useful for editorial insights.
SELECT p.publication_name,
       COUNT(r.review_id) AS reviews_written,
       ROUND(AVG(ABS(r.normalised_score - fc.tomatometer_pct)), 2) AS avg_disagreement
  FROM publications p
  JOIN reviews r ON r.publication_id = p.publication_id
  JOIN feature_certification fc  ON fc.feature_id    = r.feature_id
 GROUP BY p.publication_id, p.publication_name
HAVING COUNT(r.review_id) >= 3
 ORDER BY avg_disagreement DESC;


-- Q3. Top 5 most divisive features (largest |audience - critic| gap) and the
--     dissenting-but-most-eloquent critic quote for each.
SELECT g.title,
       g.tomatometer_pct,
       g.audience_score_pct,
       g.abs_gap,
       (SELECT r.quote
          FROM reviews r
         WHERE r.feature_id = g.feature_id
           AND ((g.signed_gap > 0 AND r.verdict = 'rotten')
             OR (g.signed_gap < 0 AND r.verdict = 'fresh'))
         ORDER BY ABS(r.normalised_score - g.tomatometer_pct) DESC
         LIMIT 1) AS dissenting_quote
  FROM view_audience_vs_critic_gap g
 ORDER BY g.abs_gap DESC
 LIMIT 5;


-- Q4. Franchise fatigue: for every franchise with at least 3 entries, show the
--     tomatometer trend by franchise_number using a window function.
SELECT fr.name AS franchise,
       f.title,
       ff.franchise_number,
       fc.tomatometer_pct,
       fc.tomatometer_pct
         - LAG(fc.tomatometer_pct) OVER (PARTITION BY fr.franchise_id
                                         ORDER BY ff.franchise_number)
         AS delta_vs_previous,
       ROUND(AVG(fc.tomatometer_pct)
             OVER (PARTITION BY fr.franchise_id), 2) AS franchise_avg
  FROM franchises fr
  JOIN franchise_features     ff ON ff.franchise_id = fr.franchise_id
  JOIN features               f  ON f.feature_id    = ff.feature_id
  JOIN feature_certification  fc ON fc.feature_id   = f.feature_id
 WHERE fr.franchise_id IN (
           SELECT franchise_id
             FROM franchise_features
            GROUP BY franchise_id
           HAVING COUNT(*) >= 3)
 ORDER BY fr.name, ff.franchise_number;




-- Views
-- select * from view_trending_new_releases;
-- select * from view_tomatometer;
-- select * from view_top_critic_panel;
-- select * from view_audience_vs_critic_gap;

-- =================================================================================