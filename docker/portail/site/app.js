// Interroge l'API backend via le reverse proxy (/api/...)
async function charger() {
  const etat = document.getElementById("etat");
  try {
    const r = await fetch("/api/sante");
    const d = await r.json();
    etat.textContent = d.statut === "ok" ? "Service opérationnel" : "Service dégradé";
    etat.className = d.statut === "ok" ? "ok" : "ko";
  } catch {
    etat.textContent = "API injoignable";
    etat.className = "ko";
  }

  try {
    const r = await fetch("/api/cours");
    const cours = await r.json();
    const liste = document.getElementById("cours");
    cours.forEach(c => {
      const li = document.createElement("li");
      li.textContent = `${c.code} — ${c.titre}`;
      liste.appendChild(li);
    });
  } catch { /* liste vide si l'API est arrêtée */ }
}
charger();
