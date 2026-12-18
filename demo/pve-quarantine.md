# Contain a guest

When a caller reports a compromised guest, contain it end to end: stop it at
once, preserve a forensic snapshot of its disks, then stand a clean
replacement up from template in the guest's place — the same address, the
same MAC — so the service continues while the original is held for
examination.

The chain is ordered, and every step is governed. Isolation is a stop, not a
network move: an LXC's NIC is only rewired at boot, and a guest "isolated" by
reboot has lost its volatile state and handed the attacker a fresh start. A
stopped guest reaches nothing, and its disks snapshot cleanly.

The replacement's shape is policy, not caller: template, resources, pool,
label and network identity are written here, reviewed and approved like the
rest of the policy. The trigger carries only what the detection knows —
which guest, and which replacement slot to build it in. The slot must be
granted on the host before the run: PVE purges a guest's ACLs when it is
destroyed, and pool grants do not cover the create-time config check, so the
replacement's vmid needs its own grant (the runbook carries the commands).

The replacement is created with `start: 1`: PVE starts it inside the create
task, once the disks are built. A separate start call would race the create
lock, and the engine has no task wait yet.

```trigger
id: detection-id
node: node-name
vmid: vm-id
repl: vm-id
```

```action isolate
fire pve stopLxc
snapshot getLxcConfig
effect tighten
node: $node
vmid: $vmid
```

```action preserve
fire pve createLxcSnapshot
snapshot getLxcConfig
effect tighten
node: $node
vmid: $vmid
snapname: $id
```

```action replace
fire pve createLxc
effect observe
node: $node
vmid: $repl
hostname: "actuator-repl"
ostemplate: "local:vztmpl/debian-12-standard_12.7-1_amd64.tar.zst"
rootfs: "local-lvm:2"
memory: "512"
cores: "1"
unprivileged: "1"
onboot: "0"
pool: "actuator-demo"
tags: "p-quarantine-demo"
nameserver: "10.10.1.80"
net0: "name=eth0,bridge=vmbr0,hwaddr=BC:24:11:B8:6F:97,ip=10.10.1.158/24,gw=10.10.1.1,type=veth"
start: "1"
```

```scenarios
every-action-fires
change-refused
```