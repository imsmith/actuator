cpn-spec 1.0

# One instance handles one order. The test supplies replies and the deadline.
place inbox               -type order:request
place open                -type order:request
place check-address       -type order:request
place reserve-request     -type order:request
place reservation-pending -type order:request
place address-approved    -type order:address-reply
place address-refused     -type order:address-reply
place stock-reserved      -type order:reservation-reply
place stock-refused       -type order:reservation-reply
place deadline            -type order:timer
place reservation         -type order:reservation-reply
place no-reservation      -type order:reservation-reply
place correcting          -type order:request
place release-request     -type order:reservation-reply
place release-confirmed   -type order:release-reply
place ready-to-label      -type order:reservation-reply
place corrected           -type order:result

transition start {
  in  {inbox order}
  out {open $order} {check-address $order} {reserve-request $order}
}

transition request-reservation {
  in  {open order} {reserve-request request}
  out {open $order} {reservation-pending $request}
}

# A reply can arrive while the saga is open or while it is correcting.
transition record-reservation {
  in  {reservation-pending request} {stock-reserved receipt}
  guard {local {$request(order_id) eq $receipt(order_id)}}
  out {reservation $receipt}
}

transition record-stock-refusal {
  in  {reservation-pending request} {stock-refused refusal}
  guard {local {$request(order_id) eq $refusal(order_id)}}
  out {no-reservation $refusal}
}

transition stop-on-stock-refusal {
  priority 1
  in  {open order} {no-reservation refusal}
  out {correcting $order} {no-reservation $refusal}
}

transition stop-on-address-refusal {
  priority 1
  in  {open order} {address-refused refusal}
  guard {local {$order(order_id) eq $refusal(order_id)}}
  out {correcting $order}
}

transition stop-at-deadline {
  priority 1
  in  {open order} {deadline timer}
  out {correcting $order}
}

# Both receipts are required. Neither branch dictates which receipt comes first.
transition allow-label {
  in  {open order} {address-approved address} {reservation receipt}
  guard {local {$order(order_id) eq $address(order_id) && $order(order_id) eq $receipt(order_id)}}
  out {ready-to-label $receipt}
}

transition settle-before-reservation-request {
  in  {correcting order} {reserve-request request}
  out {corrected $order}
}

transition settle-after-stock-refusal {
  in  {correcting order} {no-reservation refusal}
  out {corrected $order}
}

transition request-release {
  in  {correcting order} {reservation receipt}
  out {release-request $receipt}
}

transition settle-after-release {
  in  {release-request receipt} {release-confirmed release}
  guard {local {$receipt(reservation_id) eq $release(reservation_id)}}
  out {corrected $release}
}
