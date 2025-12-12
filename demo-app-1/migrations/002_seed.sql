INSERT INTO users (name, email)
SELECT
    'User ' || n,
    'user' || n || '@example.com'
FROM generate_series(1, 100) AS n
ON CONFLICT (email) DO NOTHING;
