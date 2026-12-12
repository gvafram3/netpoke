#ifndef NODE_HOLD_H
#define NODE_HOLD_H

/* NetPoke point-B hook (Amendment 3, P1): ask netpoke_noded on the node to hold the bottleneck queue during a pause.
 * Switched on ONLY when SLOWPOKE_NODE_HOLD_SOCK names the helper's unix socket. When it is unset or empty,
 * node_hold_init_from_env() does nothing and node_hold()/node_release() return at once: Poker behaves exactly as before. */
int node_hold_init_from_env(void);
void node_hold(void);
void node_release(void);

#endif
