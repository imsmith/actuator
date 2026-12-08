# two-lamps — starts from a rule, not a desire; the vocabulary is read back from it
name two-lamps
target lamp
import two-lamps
import lamp-types
inbound /t/two-lamps
rule {rule two-lamps {
  context actuator.two_lamps

  when CMD_TWO_LAMPS {                        ; listener: POST /t/two-lamps, body is two-lamps:trigger
    set prior = [LAMP::getState ?device]      ; observe — kept across firings for the revert
    if ?state == "on" {                       ; a branch: guard {local {$r(state) eq "on"}} on each step inside
      [LAMP::setState ?device ?state]         ; tighten · OBJECT.EDIT · PUT /devices/{id}/state
      [LAMP::setState ?other ?state]
    } else {
      [LAMP::setState ?device "off"]
    }
  }

  when CMD_TWO_LAMPS_REVERT {                 ; PR-04: the declared inverse of every tighten above
    [LAMP::setState ?device $prior]
  }
}
}
