# Local failure-test run (Azurite), 2026-11-28

```
Clearing queues and results...

1. A successful simulation
    {"time":"2026-11-28T14:55:35.831Z","event":"claimed","id":"0e6bb82c-177f-46ce-b4f2-ce1e3c677cd6","attempt":1,"text":"{\"case\":\"reference\",\"seed\":1000}"}
    {"time":"2026-11-28T14:55:35.835Z","event":"running","id":"0e6bb82c-177f-46ce-b4f2-ce1e3c677cd6","attempt":1,"case":"reference","seed":1000,"blob":"dab316d/reference/1000.json"}
    reference 1000 done
    {"time":"2026-11-28T14:56:32.013Z","event":"uploaded","id":"0e6bb82c-177f-46ce-b4f2-ce1e3c677cd6","attempt":1,"case":"reference","seed":1000,"blob":"dab316d/reference/1000.json","durationMs":56171,"bytes":4080}
    {"time":"2026-11-28T14:56:32.016Z","event":"completed","id":"0e6bb82c-177f-46ce-b4f2-ce1e3c677cd6","attempt":1,"case":"reference","seed":1000,"blob":"dab316d/reference/1000.json","durationMs":56171}
  PASS  result stored
  PASS  same hash as the laptop
  PASS  queue empty

2. Repeated submission of the same case
    {"time":"2026-11-28T14:56:33.935Z","event":"claimed","id":"53053d5c-0658-4861-b56c-f6ba9c3f8929","attempt":1,"text":"{\"case\":\"reference\",\"seed\":1000}"}
    {"time":"2026-11-28T14:56:33.939Z","event":"duplicate_skipped","id":"53053d5c-0658-4861-b56c-f6ba9c3f8929","attempt":1,"case":"reference","seed":1000,"blob":"dab316d/reference/1000.json"}
  PASS  skipped without re-running
  PASS  still exactly one result

3. An invalid simulation request
    {"time":"2026-11-28T14:56:35.073Z","event":"claimed","id":"1f89ea91-3bab-4843-8bb5-4756c1d0e8ad","attempt":1,"text":"{\"case\":\"nonsense\",\"seed\":1}"}
    {"time":"2026-11-28T14:56:35.080Z","event":"poisoned","id":"1f89ea91-3bab-4843-8bb5-4756c1d0e8ad","attempt":1,"reason":"invalid: unknown case: \"nonsense\""}
  PASS  sent to poison queue
  PASS  not retried

4. A container failure on every attempt
    {"time":"2026-11-28T14:56:36.583Z","event":"claimed","id":"df63ea77-8a8c-4a5a-b4f9-e8ba4f2661cc","attempt":1,"text":"{\"case\":\"storm\",\"seed\":1,\"inject\":\"crash\"}"}
    {"time":"2026-11-28T14:56:36.588Z","event":"failed","id":"df63ea77-8a8c-4a5a-b4f9-e8ba4f2661cc","attempt":1,"case":"storm","seed":1,"blob":"dab316d/storm/1.json","error":"injected crash","retryInSeconds":2,"durationMs":2}
    {"time":"2026-11-28T14:56:39.991Z","event":"claimed","id":"df63ea77-8a8c-4a5a-b4f9-e8ba4f2661cc","attempt":2,"text":"{\"case\":\"storm\",\"seed\":1,\"inject\":\"crash\"}"}
    {"time":"2026-11-28T14:56:39.995Z","event":"failed","id":"df63ea77-8a8c-4a5a-b4f9-e8ba4f2661cc","attempt":2,"case":"storm","seed":1,"blob":"dab316d/storm/1.json","error":"injected crash","retryInSeconds":4,"durationMs":2}
    {"time":"2026-11-28T14:56:45.398Z","event":"claimed","id":"df63ea77-8a8c-4a5a-b4f9-e8ba4f2661cc","attempt":3,"text":"{\"case\":\"storm\",\"seed\":1,\"inject\":\"crash\"}"}
    {"time":"2026-11-28T14:56:45.403Z","event":"failed","id":"df63ea77-8a8c-4a5a-b4f9-e8ba4f2661cc","attempt":3,"case":"storm","seed":1,"blob":"dab316d/storm/1.json","error":"injected crash","retryInSeconds":8,"durationMs":2}
    {"time":"2026-11-28T14:56:54.797Z","event":"claimed","id":"df63ea77-8a8c-4a5a-b4f9-e8ba4f2661cc","attempt":4,"text":"{\"case\":\"storm\",\"seed\":1,\"inject\":\"crash\"}"}
    {"time":"2026-11-28T14:56:54.804Z","event":"poisoned","id":"df63ea77-8a8c-4a5a-b4f9-e8ba4f2661cc","attempt":4,"reason":"failed 3 attempts"}
  PASS  three failed attempts
  PASS  then poisoned, not looped

5. A temporary Blob upload failure, then a successful retry
    {"time":"2026-11-28T14:56:55.984Z","event":"claimed","id":"ea3e013f-e60b-4959-afcb-ab0b31efb485","attempt":1,"text":"{\"case\":\"storm\",\"seed\":1000,\"inject\":\"fail-upload-once\"}"}
    {"time":"2026-11-28T14:56:55.986Z","event":"running","id":"ea3e013f-e60b-4959-afcb-ab0b31efb485","attempt":1,"case":"storm","seed":1000,"blob":"dab316d/storm/1000.json"}
    storm 1000 done
    {"time":"2026-11-28T14:57:51.860Z","event":"failed","id":"ea3e013f-e60b-4959-afcb-ab0b31efb485","attempt":1,"case":"storm","seed":1000,"blob":"dab316d/storm/1000.json","error":"injected upload failure","retryInSeconds":2,"durationMs":55874}
    {"time":"2026-11-28T14:57:55.292Z","event":"claimed","id":"ea3e013f-e60b-4959-afcb-ab0b31efb485","attempt":2,"text":"{\"case\":\"storm\",\"seed\":1000,\"inject\":\"fail-upload-once\"}"}
    {"time":"2026-11-28T14:57:55.295Z","event":"running","id":"ea3e013f-e60b-4959-afcb-ab0b31efb485","attempt":2,"case":"storm","seed":1000,"blob":"dab316d/storm/1000.json"}
    storm 1000 done
    {"time":"2026-11-28T14:58:51.335Z","event":"uploaded","id":"ea3e013f-e60b-4959-afcb-ab0b31efb485","attempt":2,"case":"storm","seed":1000,"blob":"dab316d/storm/1000.json","durationMs":56033,"bytes":4076}
    {"time":"2026-11-28T14:58:51.338Z","event":"completed","id":"ea3e013f-e60b-4959-afcb-ab0b31efb485","attempt":2,"case":"storm","seed":1000,"blob":"dab316d/storm/1000.json","durationMs":56033}
  PASS  result stored
  PASS  stored by attempt 2

6. Crash after the upload, before the delete (at-least-once redelivery)
    {"time":"2026-11-28T14:58:53.114Z","event":"claimed","id":"7c1ce414-99ff-4bcc-b1c7-9040379e5ecc","attempt":1,"text":"{\"case\":\"storm\",\"seed\":8919,\"inject\":\"crash-after-upload\"}"}
    {"time":"2026-11-28T14:58:53.117Z","event":"running","id":"7c1ce414-99ff-4bcc-b1c7-9040379e5ecc","attempt":1,"case":"storm","seed":8919,"blob":"dab316d/storm/8919.json"}
    storm 8919 done
    {"time":"2026-11-28T14:59:45.294Z","event":"uploaded","id":"7c1ce414-99ff-4bcc-b1c7-9040379e5ecc","attempt":1,"case":"storm","seed":8919,"blob":"dab316d/storm/8919.json","durationMs":52171,"bytes":4048}
    {"time":"2026-11-28T14:59:45.294Z","event":"injected_crash_after_upload","id":"7c1ce414-99ff-4bcc-b1c7-9040379e5ecc","attempt":1,"case":"storm","seed":8919,"blob":"dab316d/storm/8919.json"}
    ...waiting for the message to reappear
    {"time":"2026-11-28T15:00:06.705Z","event":"claimed","id":"7c1ce414-99ff-4bcc-b1c7-9040379e5ecc","attempt":2,"text":"{\"case\":\"storm\",\"seed\":8919,\"inject\":\"crash-after-upload\"}"}
    {"time":"2026-11-28T15:00:06.709Z","event":"duplicate_skipped","id":"7c1ce414-99ff-4bcc-b1c7-9040379e5ecc","attempt":2,"case":"storm","seed":8919,"blob":"dab316d/storm/8919.json"}
  PASS  redelivery recognised as done
  PASS  one result for that job

7. A run longer than the visibility timeout (20 s here)
  PASS  still hidden mid-run
    {"time":"2026-11-28T15:00:07.832Z","event":"claimed","id":"f557e2c7-40fa-490d-a9e8-9b6f7ec6432a","attempt":1,"text":"{\"case\":\"moon\",\"seed\":1000}"}
    {"time":"2026-11-28T15:00:07.834Z","event":"running","id":"f557e2c7-40fa-490d-a9e8-9b6f7ec6432a","attempt":1,"case":"moon","seed":1000,"blob":"dab316d/moon/1000.json"}
    moon 1000 done
    {"time":"2026-11-28T15:00:49.567Z","event":"uploaded","id":"f557e2c7-40fa-490d-a9e8-9b6f7ec6432a","attempt":1,"case":"moon","seed":1000,"blob":"dab316d/moon/1000.json","durationMs":41727,"bytes":4137}
    {"time":"2026-11-28T15:00:49.569Z","event":"completed","id":"f557e2c7-40fa-490d-a9e8-9b6f7ec6432a","attempt":1,"case":"moon","seed":1000,"blob":"dab316d/moon/1000.json","durationMs":41727}
  PASS  lease was renewed
  PASS  completed once

8. Several jobs at once, including the same job twice
    {"time":"2026-11-28T15:00:52.120Z","event":"claimed","id":"d4c74004-34f4-4a2a-8cae-030807c9a10d","attempt":1,"text":"{\"case\":\"deep\",\"seed\":1000}"}
    {"time":"2026-11-28T15:00:52.127Z","event":"running","id":"d4c74004-34f4-4a2a-8cae-030807c9a10d","attempt":1,"case":"deep","seed":1000,"blob":"dab316d/deep/1000.json"}
    deep 1000 done
    {"time":"2026-11-28T15:02:05.251Z","event":"uploaded","id":"d4c74004-34f4-4a2a-8cae-030807c9a10d","attempt":1,"case":"deep","seed":1000,"blob":"dab316d/deep/1000.json","durationMs":73119,"bytes":4058}
    {"time":"2026-11-28T15:02:05.253Z","event":"completed","id":"d4c74004-34f4-4a2a-8cae-030807c9a10d","attempt":1,"case":"deep","seed":1000,"blob":"dab316d/deep/1000.json","durationMs":73119}
    {"time":"2026-11-28T15:00:52.377Z","event":"claimed","id":"e37b0ede-9a6c-4b3a-b87a-91daa817d01e","attempt":1,"text":"{\"case\":\"reference\",\"seed\":5000}"}
    {"time":"2026-11-28T15:00:52.384Z","event":"running","id":"e37b0ede-9a6c-4b3a-b87a-91daa817d01e","attempt":1,"case":"reference","seed":5000,"blob":"dab316d/reference/5000.json"}
    reference 5000 done
    {"time":"2026-11-28T15:02:16.508Z","event":"uploaded","id":"e37b0ede-9a6c-4b3a-b87a-91daa817d01e","attempt":1,"case":"reference","seed":5000,"blob":"dab316d/reference/5000.json","durationMs":84117,"bytes":3982}
    {"time":"2026-11-28T15:02:16.511Z","event":"completed","id":"e37b0ede-9a6c-4b3a-b87a-91daa817d01e","attempt":1,"case":"reference","seed":5000,"blob":"dab316d/reference/5000.json","durationMs":84117}
    {"time":"2026-11-28T15:00:52.281Z","event":"claimed","id":"3a2b9865-4302-439a-a0b1-87d8e0d20077","attempt":1,"text":"{\"case\":\"reference\",\"seed\":5000}"}
    {"time":"2026-11-28T15:00:52.286Z","event":"running","id":"3a2b9865-4302-439a-a0b1-87d8e0d20077","attempt":1,"case":"reference","seed":5000,"blob":"dab316d/reference/5000.json"}
    reference 5000 done
    {"time":"2026-11-28T15:02:16.851Z","event":"already_stored","id":"3a2b9865-4302-439a-a0b1-87d8e0d20077","attempt":1,"case":"reference","seed":5000,"blob":"dab316d/reference/5000.json","durationMs":84559}
    {"time":"2026-11-28T15:02:16.853Z","event":"completed","id":"3a2b9865-4302-439a-a0b1-87d8e0d20077","attempt":1,"case":"reference","seed":5000,"blob":"dab316d/reference/5000.json","durationMs":84559}
  PASS  all handled
  PASS  deep stored
  PASS  the race kept one result

19 passed, 0 failed. Full log: test-run.log
```
