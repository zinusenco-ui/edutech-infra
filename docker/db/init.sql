-- Initialisation de la base EduTech (exécuté au premier démarrage du volume)
CREATE TABLE IF NOT EXISTS cours (
    id     SERIAL PRIMARY KEY,
    code   VARCHAR(20)  NOT NULL UNIQUE,
    titre  VARCHAR(200) NOT NULL,
    cree_le TIMESTAMP   NOT NULL DEFAULT NOW()
);

INSERT INTO cours (code, titre) VALUES
    ('420-3R4-VL', 'Administration des réseaux'),
    ('420-2B4-VL', 'Programmation orientée objet'),
    ('420-4S5-VL', 'Sécurité informatique'),
    ('420-3D4-VL', 'Bases de données')
ON CONFLICT (code) DO NOTHING;
