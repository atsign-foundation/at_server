## 2.1.0
- feat: `RedisConnectionManager.init` and `RedisConnectionPool` take
  `maxPoolSize`, the most Redis connections the pool holds (15 when not given).
- fix: the pool never holds more connections than its most, also when lookups arrive together; a lookup that finds every connection busy waits for one, where it was failed.
- fix: a lookup's Redis work has 5 seconds in all; one that fails or runs out of time is failed, its connection is closed, and the idle connections are closed with it; a replacement is opened when a lookup needs one. A connection whose command threw was kept, and after as many failures as the most every lookup failed until a restart.
- fix: an error raised on a Redis connection outside any command is logged, where it could end the process.
## 2.0.7
- build[deps]: Upgraded the following package:
  - at_commons to v5.0.1
  - at_utils to v3.0.19
  - at_persistence_spec to v2.0.14
  - lints to v5.0.0
  - test to v1.25.8
  - mockito to v5.4.4
  - coverage to v1.10.0
## 2.0.6
- changed at_commons and at_utils dependency version
## 2.0.5
- upgrade persistence spec version
## 2.0.4
- changed at_utils and at_commons dependency version 