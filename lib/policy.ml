type t = { attempts : int; retry : Definition.retry option; timeout_ms : int option }

let effective (g : Definition.t) (n : Definition.node) =
  let defaults = Option.value g.defaults ~default:{ Definition.retry = None; timeout_ms = None } in
  let retry = match n.retry with Some r -> Some r | None -> defaults.retry in
  let timeout_ms = match n.timeout_ms with Some t -> Some t | None -> defaults.timeout_ms in
  { attempts = (match retry with Some r -> max 1 r.max_attempts | None -> 1); retry; timeout_ms }

let delay_ms (r : Definition.retry) ~attempt ~draw =
  let base = float r.initial_ms *. (r.backoff ** float (attempt - 1)) in
  let capped = Float.min base (float r.max_ms) in
  int_of_float (Float.round (if r.jitter then capped *. draw else capped))
