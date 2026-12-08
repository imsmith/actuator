# home — the presence sensor and the lights, as said to the omnibox
name home
target home
import avx-common
inbound /t/home
said {when the presence sensor detects someone is there, turn on the lights.}
heard -
said {after 10 minutes of no one there, turn off the lights.}
heard -
said {never turn the lights off when someone is there.}
heard -
