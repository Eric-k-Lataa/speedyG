use speedyG::persistence::{cargar_desde, guardar_en};
use speedyG::scheduler::Scheduler;
use std::fs;
use std::time::{SystemTime, UNIX_EPOCH};

#[test]
fn trabajo_nuevo_persiste_tras_recuperacion_por_sqlite_corrupto() {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let dir = std::env::temp_dir().join(format!("speedyg_bug147_{}_{}", std::process::id(), nanos));
    fs::create_dir_all(&dir).unwrap();

    let ruta_db = dir.join("speedyg.db");
    let ruta_json = dir.join("scheduler.json");

    // 1. Estado inicial persistido en SQLite y JSON
    let mut sched_inicial = Scheduler::new();
    let id_base = sched_inicial
        .add_job("echo".to_string(), vec!["base".to_string()])
        .unwrap()
        .get_id();
    guardar_en(&sched_inicial, &ruta_db, &ruta_json).unwrap();

    // 2. Corromper speedyg.db dejando scheduler.json intacto
    fs::write(&ruta_db, b"\xde\xad\xbe\xef\x00\x00\x00\x00").unwrap();

    // 3. Primer reinicio: recupera desde JSON, aísla .corrupt y reconstruye speedyg.db
    let mut sched_recuperado = cargar_desde(&ruta_db, &ruta_json);
    assert!(sched_recuperado.get_job(id_base).is_some());
    assert!(dir.join("speedyg.db.corrupt").exists());

    // 4. Aceptar y persistir trabajo nuevo tras la recuperación
    let id_nuevo = sched_recuperado
        .add_job("echo".to_string(), vec!["c3-nuevo".to_string()])
        .unwrap()
        .get_id();
    guardar_en(&sched_recuperado, &ruta_db, &ruta_json).unwrap();

    // 5. Segundo reinicio: verificar que tanto el trabajo base como el nuevo sobreviven
    let sched_final = cargar_desde(&ruta_db, &ruta_json);
    assert!(sched_final.get_job(id_base).is_some());
    assert!(sched_final.get_job(id_nuevo).is_some());

    let _ = fs::remove_dir_all(&dir);
}
