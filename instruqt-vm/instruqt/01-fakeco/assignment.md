---
slug: fakeco
type: challenge
title: Your FakeCo
teaser: Your own copy of the app, sending to your own Honeycomb.
tabs:
  - title: FakeCo
    type: service
    hostname: vm
    path: /
    port: 30080
  - title: Terminal
    type: terminal
    hostname: vm
difficulty: basic
timelimit: 3600
---
The app on the left runs on this VM only. Its telemetry goes to the Honeycomb team of the key you gave, and nobody else can change what it sends.

- The collector's configuration: `/opt/fakeco/instruqt-vm/collector/honeycomb.yaml`. After a change run `/opt/fakeco/instruqt-vm/install.sh apply`.
- The code: `/opt/fakeco/services`. After a change run `/opt/fakeco/instruqt-vm/install.sh build`.
- Is it sending? `/opt/fakeco/instruqt-vm/install.sh status`.
- No key, or a wrong one: `/opt/fakeco/instruqt-vm/install.sh keys`.
