-record(shard_stats, {
    shard_id :: integer(),
    cache_bytes :: integer(),
    cache_evictions :: integer(),
    n_keys :: integer(),
    cache_budget :: integer()
}).
