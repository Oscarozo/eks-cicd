# MongoDB replica set lab: elections, failover and backup/restore

Date: 21 Dec 2026. A local lab on Docker (MongoDB 8, three nodes, no volumes, no auth). It's practice for the operations side of MongoDB, not a production setup.

## Setup

```bash
docker network create mongo-lab
for i in 1 2 3; do
  docker run -d --name m$i --net mongo-lab mongo:8 --replSet rs0 --bind_ip_all
done
docker exec -it m1 mongosh --eval 'rs.initiate({_id:"rs0",members:[
  {_id:0,host:"m1:27017"},{_id:1,host:"m2:27017"},{_id:2,host:"m3:27017"}]})'
```

- `docker network create`: a user-defined network gives DNS by container name, so members find each other as `m1`, `m2`, `m3`.
- `--replSet rs0`: the node joins a replica set called `rs0` and waits for a config.
- `--bind_ip_all`: listen on all interfaces. The default is localhost only, so the other members couldn't connect.
- `rs.initiate`: run once on one node. It writes the config (the `_id` must match `--replSet`), spreads it to the others, and the first election runs (term 1). Each member gets 1 vote and priority 1.

Missing compared with production: persistent volumes, authentication between members (keyfile or x.509), users, TLS, members in different AZs.

Cleanup: `docker rm -f m1 m2 m3 && docker network rm mongo-lab`

## Reading `rs.status()`

| Field | Meaning |
|---|---|
| `myState` | State of the node you're connected to: 1 = PRIMARY, 2 = SECONDARY |
| `term` | Election counter. A higher term means an election happened. A returning old primary sees a lower term and steps down (fencing, same idea as epochs in HDFS HA or terms in Raft) |
| `heartbeatIntervalMillis` | Members ping each other every 2 s |
| `votingMembersCount` / `majorityVoteCount` | 3 voters, so a primary needs 2 votes |
| `writeMajorityCount` | 2: a `w:"majority"` write needs 2 data-bearing voting members, the primary included |
| `optimes.lastCommittedOpTime` | Last write confirmed by a majority. Writes after it can be rolled back on failover |
| `members[].optime` | Gap between the primary's optime and a secondary's = replication lag |
| `members[].syncSourceHost` | Where each secondary copies the oplog from |

What I check first: which member is primary and whether the term changed recently, `health: 1` on every member, and replication lag.

## Quorum

- A candidate votes for itself, then asks the others. It needs a majority of the **configured** voting members (2 of 3), not of the live ones.
- With 3 members you can lose 1. Lose 2 and the last one stays SECONDARY and refuses writes. This prevents split brain: both sides of a partition can't each elect a primary.
- Seen in the lab: with m3 stopped, pausing or killing the primary left m2 alone with 1 vote. No election happened, and the set had no primary until a second member came back.

## Failover measurements

| Test | Command | Time without a primary |
|---|---|---|
| Graceful shutdown | `docker stop` (SIGTERM) | about 1 s. The primary steps down and hands over |
| Crash | `docker kill` (SIGKILL) | about 10 s (kill at 17:07:20, new primary at 17:07:30) |
| Hang / partition | `docker pause` | about 10–12 s (pause not timestamped) |

Accurate to about ±1 s, because the loop takes ~1.5 s per line.

- The crash time matches the default `electionTimeoutMillis` of 10 s.
- After a kill, the others saw no primary almost at once (connections failed), but still had to wait for the timeout. After a pause, the others kept trusting the frozen primary until the timeout. A hung node is harder to detect than a dead one.
- A restarted old primary came back as SECONDARY and followed the new primary. With equal priorities it doesn't take the primary role back.
- During the window, writes fail. Drivers retry a write once, so applications should tolerate ~10–15 s of write errors. Lowering the election timeout speeds failover but causes false elections on unreliable networks (relevant to satellite links).

Loop used to watch every member's view:

```bash
while true; do l="$(date +%T)"; for m in m1 m2 m3; do r=$(docker exec $m mongosh --quiet --eval 'db.hello().primary' 2>/dev/null); l="$l | $m: ${r:-?}"; done; echo "$l"; sleep 1; done
```

## Connecting: direct vs replica set URI

- `docker exec m1 mongosh` connects directly to m1. When m1 was a secondary, a write failed with `MongoServerError: not primary`.
- With `mongodb://m1,m2,m3/?replicaSet=rs0` the driver finds the primary, including after a failover. The same write succeeded.
- Read preference: `primary` (default), `secondaryPreferred`, `nearest`. Reads from secondaries can return old data.

## Backup and restore

```bash
# backup from a secondary, so the primary carries no extra load
docker exec m2 mongodump --uri "mongodb://m2:27017/?directConnection=true" --oplog --out /tmp/bk
# restore through the replica set (writes go to the primary)
docker exec m2 mongorestore --uri "mongodb://m1,m2,m3/?replicaSet=rs0" --oplogReplay /tmp/bk
```

Result: 1,001 documents, dropped to 0, restored to 1,001.

- `--oplog` saves the writes made while the dump runs. `--oplogReplay` applies them, so the backup reflects one moment.
- `dumped 1 oplog entry` / `applied 0`: nothing was writing, so the entry was a periodic no-op.
- `prelude.json` warning: harmless, an info file that `mongorestore` doesn't use.
- After a restore, check document counts **and indexes**. Missing indexes cause slow queries.

### Production options

| Method | Good for | Weakness |
|---|---|---|
| `mongodump` / `mongorestore` | Small databases, one collection, migrations | Slow on large data; indexes rebuilt; RPO = time since last dump |
| EBS / filesystem snapshots | Large databases, fast restores | Needs consistency (journal on the same volume, or `fsyncLock`); RPO = time since last snapshot |
| Continuous oplog archiving (Atlas, Percona Backup for MongoDB) | Point-in-time recovery | More moving parts, storage cost |

RPO and RTO decide the method. Restore drills prove the RTO: a backup that has never been restored doesn't count.

## For the interview

- "I haven't run MongoDB in production, but I set up a three-node replica set and practiced the operations side: I killed the primary and timed the election, lost quorum on purpose, and did a dump and restore."
- "A graceful step-down took about 1 second; a crashed primary left the set without a primary for about 10 seconds, matching the default election timeout."
- A replica set member on a ship, with the rest in AWS, would be a poor design: elections need a majority, so a dropping satellite link causes elections or leaves the ship read-only. Ask how GO's data moves between ships and the cloud.
