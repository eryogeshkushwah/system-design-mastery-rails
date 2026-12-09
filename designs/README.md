# Runnable designs

The chapters each teach one building block. A design wires several of them together into one service and runs it under traffic, so you can watch a whole interview answer work, not just its parts.

Every design requires its chapters unchanged: nothing is copied or re-implemented. Like the chapters, each one has a demo whose real output is in its README, and specs.

| # | Design | Built from | What the demo shows |
|---|---|---|---|
| 01 | [URL shortener](01-url-shortener/) | 01, 02, 03, 05 | 85% of 100,000 redirects never reach the database; a new cache server raises database reads 40% with a hash ring and 166% with `hash % N`; a scraper's 10,000 guesses find 0 links |
| 02 | [Chat app](02-chat-app/) | 06, 13 | Clocks 80 ms apart misorder 14.0% of replies, sequence numbers 0; lost replies make 476 duplicate messages without a `client_message_id`, 0 with one; 100 crash-prone phones all show every message once, in order |
| 03 | [Payment system](03-payment-system/) | 06, 13, 14 | 543 of 2,000 orders charged more than once without idempotency keys, 177 with keys at the API only, 0 with the same key passed to the card provider; calling a timeout a failure charges 93 customers for failed orders; reconciliation refunds all 750 extra charges |
| 04 | [News feed](04-news-feed/) | 02, 06 | Pushing to every follower falls 150 s behind because of a few celebrities; pulling reads 25.6 post lists per timeline; the hybrid has no lag with 12% of push's writes and 51% of pull's reads, and all three show 10,000 of 10,000 users the same timeline |

Designs 01 to 04 each pair with a [mock interview](../interviews/): the interview gives the full 45-minute answer, and the design runs its core.
