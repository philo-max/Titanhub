import type { SqliteStorage } from './storage';

export interface EpisodeKey {
  pluginId: string;
  mediaId: string;
  chapterId: string;
}

const episodeWhere = "plugin_id = ? AND media_id = ? AND episode = ? AND (user_hash IS NULL OR user_hash <> 'seed')";
const episodeArgs = ({ pluginId, mediaId, chapterId }: EpisodeKey) => [pluginId, mediaId, chapterId];

interface SqliteDanmakuRow {
  id: number;
  content: string;
  time_offset: number;
  color: string;
}

const toComment = (row: SqliteDanmakuRow) => ({
  id: `danmaku-${row.id}`,
  text: row.content,
  time: row.time_offset,
  color: row.color,
});

export function sqliteListDanmaku(storage: SqliteStorage, key: EpisodeKey) {
  return storage.query<SqliteDanmakuRow>(
    `SELECT id, content, time_offset, color FROM danmaku WHERE ${episodeWhere} ORDER BY time_offset ASC, id ASC LIMIT 1000;`,
    episodeArgs(key)
  ).map(toComment);
}

export function sqliteInsertDanmaku(
  storage: SqliteStorage,
  key: EpisodeKey,
  comment: { text: string; time: number; color: string; userHash: string }
) {
  // Read the inserted ID on this connection before persisting: sql.js export can
  // reset connection state. The transaction also prevents partial writes.
  return storage.transaction(() => {
    storage.run(
      `INSERT INTO danmaku (plugin_id, media_id, episode, time_offset, content, color, user_hash, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?);`,
      [...episodeArgs(key), comment.time, comment.text, comment.color, comment.userHash, new Date().toISOString()]
    );
    const row = storage.queryOne<SqliteDanmakuRow>(
      'SELECT id, content, time_offset, color FROM danmaku WHERE id = last_insert_rowid();'
    );
    if (!row) throw new Error('Danmaku insert returned no row.');
    return toComment(row);
  });
}

export function sqliteDanmakuStats(storage: SqliteStorage, key: EpisodeKey) {
  const args = episodeArgs(key);
  const counts = storage.queryOne<{ total: number; activeUsers: number }>(
    `SELECT COUNT(*) AS total, COUNT(DISTINCT user_hash) AS activeUsers FROM danmaku WHERE ${episodeWhere};`, args
  );
  return {
    total: counts?.total ?? 0,
    activeUsers: counts?.activeUsers ?? 0,
    colors: storage.query<{ color: string; cnt: number }>(
      `SELECT color, COUNT(*) AS cnt FROM danmaku WHERE ${episodeWhere} GROUP BY color ORDER BY cnt DESC LIMIT 10;`, args
    ),
    heat: storage.query<{ segment_start: number; density: number }>(
      `SELECT CAST(time_offset / 30 AS INTEGER) * 30 AS segment_start, COUNT(*) AS density
       FROM danmaku WHERE ${episodeWhere} GROUP BY segment_start HAVING COUNT(*) >= 5 ORDER BY density DESC LIMIT 10;`, args
    ),
    top: storage.query<{ content: string; freq: number }>(
      `SELECT content, COUNT(*) AS freq FROM danmaku WHERE ${episodeWhere} GROUP BY content ORDER BY freq DESC LIMIT 5;`, args
    ),
  };
}

export function sqliteDanmakuHotspots(storage: SqliteStorage, key: EpisodeKey) {
  return storage.query<{ segment: number; density: number }>(
    `SELECT CAST(time_offset / 10 AS INTEGER) * 10 AS segment, COUNT(*) AS density FROM danmaku
     WHERE ${episodeWhere} GROUP BY segment ORDER BY segment;`,
    episodeArgs(key)
  );
}
