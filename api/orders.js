const MAX_REQUEST_BYTES = 16 * 1024;
const MAX_ITEMS = 50;

function text(value, maxLength) {
  return typeof value === "string" ? value.trim().slice(0, maxLength) : "";
}

function jsonError(res, status, message) {
  return res.status(status).json({ error: message });
}

module.exports = async function handler(req, res) {
  if (req.method !== "POST") {
    res.setHeader("Allow", "POST");
    return jsonError(res, 405, "Method not allowed");
  }

  const origin = req.headers.origin;
  const host = req.headers["x-forwarded-host"] || req.headers.host;
  if (origin && host) {
    try {
      if (new URL(origin).host !== host) return jsonError(res, 403, "Origin not allowed");
    } catch {
      return jsonError(res, 403, "Origin not allowed");
    }
  }

  const { SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY } = process.env;
  if (!SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY) {
    return jsonError(res, 503, "Order database is not configured");
  }

  let supabaseUrl;
  try {
    supabaseUrl = new URL(SUPABASE_URL);
    if (supabaseUrl.protocol !== "https:") throw new Error("HTTPS required");
  } catch {
    return jsonError(res, 500, "Order database configuration is invalid");
  }

  const body = req.body;
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    return jsonError(res, 400, "Invalid request body");
  }
  if (Buffer.byteLength(JSON.stringify(body), "utf8") > MAX_REQUEST_BYTES) {
    return jsonError(res, 413, "Order is too large");
  }

  const customer = {
    name: text(body.name, 120),
    phone: text(body.phone, 32),
    address: text(body.address, 300),
    notes: text(body.notes, 1000)
  };
  const phoneDigits = customer.phone.replace(/\D/g, "");
  if (!customer.name || phoneDigits.length < 7 || !customer.address) {
    return jsonError(res, 400, "Customer name, valid phone, and address are required");
  }
  if (!Array.isArray(body.items) || body.items.length === 0 || body.items.length > MAX_ITEMS) {
    return jsonError(res, 400, "Invalid order items");
  }

  const items = [];
  for (const item of body.items) {
    const name = text(item?.name, 160);
    const quantity = Number(item?.quantity);
    const price = Number(item?.price);
    const image = text(item?.image, 2048);
    if (
      !name ||
      !Number.isInteger(quantity) ||
      quantity < 1 ||
      quantity > 99 ||
      !Number.isFinite(price) ||
      price < 0 ||
      price > 1000000
    ) {
      return jsonError(res, 400, "Invalid order item");
    }
    items.push({ name, quantity, price, image });
  }

  try {
    const response = await fetch(`${supabaseUrl.origin}/rest/v1/rpc/submit_customer_order`, {
      method: "POST",
      headers: {
        apikey: SUPABASE_SERVICE_ROLE_KEY,
        Authorization: `Bearer ${SUPABASE_SERVICE_ROLE_KEY}`,
        "Content-Type": "application/json"
      },
      body: JSON.stringify({
        p_customer: customer,
        p_items: items
      })
    });

    if (!response.ok) {
      console.error("Supabase order insert failed with status", response.status);
      return jsonError(res, 502, "Could not save order");
    }

    const orderId = await response.json();
    if (typeof orderId !== "string" || !orderId) {
      console.error("Supabase order insert returned an invalid order ID");
      return jsonError(res, 502, "Could not confirm saved order");
    }
    return res.status(201).json({ orderId });
  } catch (error) {
    console.error("Order database request failed:", error.message);
    return jsonError(res, 502, "Could not save order");
  }
};
