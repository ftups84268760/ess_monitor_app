import { createClient } from "@supabase/supabase-js";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  try {
    // 1. 檢查並驗證登入授權憑證
    const authHeader = req.headers.get("Authorization");
    if (!authHeader) {
      return new Response(
        JSON.stringify({ success: false, message: "缺少登入授權憑證" }),
        { status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" } },
      );
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const supabaseAnonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
    const supabase = createClient(supabaseUrl, supabaseAnonKey, {
      global: { headers: { Authorization: authHeader } },
    });

    const { data: { user }, error: authErr } = await supabase.auth.getUser();
    if (authErr || !user) {
      return new Response(
        JSON.stringify({ success: false, message: "登入已失效，請重新登入" }),
        { status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" } },
      );
    }

    // 2. 解析請求參數與驗證角色權限（支援 root_only 嚴格把關）
    const body = await req.json().catch(() => ({}));
    const action = (body?.action ?? "list").toString();
    const requireRoot = body?.root_only === true;

    const { data: profile } = await supabase
      .from("profiles")
      .select("role")
      .eq("id", user.id)
      .maybeSingle();

    const role = (profile?.role ?? "").toString();
    const isRoot = role === "系統管理員(root)";
    const isAdmin = isRoot || role.includes("系統管理員") || role === "admin";

    if (requireRoot ? !isRoot : !isAdmin) {
      return new Response(
        JSON.stringify({
          success: false,
          message: requireRoot
            ? "權限不足：此功能僅限系統管理員(root)存取"
            : "權限不足：僅限系統管理員存取",
        }),
        { status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" } },
      );
    }

    // 3. 讀取 EMQX Cloud REST API 環境變數
    const baseUrl = (Deno.env.get("EMQX_API_URL") ?? "").replace(/\/+$/, "");
    const appId = Deno.env.get("EMQX_APP_ID") ?? "";
    const appSecret = Deno.env.get("EMQX_APP_SECRET") ?? "";

    if (!baseUrl || !appId || !appSecret) {
      return new Response(
        JSON.stringify({
          success: false,
          message: "雲端尚未設定 EMQX API 環境變數 (EMQX_API_URL / EMQX_APP_ID / EMQX_APP_SECRET)",
        }),
        { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } },
      );
    }

    const basicAuth = btoa(`${appId}:${appSecret}`);

    // 4A. 動作：強制踢除指定 Client ID（讓卡住的 DTU 自動重連）
    if (action === "kick") {
      const clientId = (body?.clientid ?? "").toString().trim();
      if (!clientId) {
        return new Response(
          JSON.stringify({ success: false, message: "缺少目標 Client ID" }),
          { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } },
        );
      }

      const kickRes = await fetch(`${baseUrl}/clients/${encodeURIComponent(clientId)}`, {
        method: "DELETE",
        headers: { Authorization: `Basic ${basicAuth}` },
      });

      if (kickRes.status === 204 || kickRes.status === 200 || kickRes.status === 404) {
        return new Response(
          JSON.stringify({
            success: true,
            message: kickRes.status === 404
              ? "該設備目前已不在線上"
              : `已中斷 ${clientId} 連線，DTU 將自動重新連線`,
          }),
          { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } },
        );
      }

      const errText = await kickRes.text();
      throw new Error(`EMQX Kick 失敗 (${kickRes.status}): ${errText}`);
    }

    // 4B. 動作：分頁抓取 EMQX 所有活躍 Clients 清單（單頁 500 筆，自動翻頁）
    const allClients: unknown[] = [];
    let page = 1;
    const limit = 500;

    while (page <= 10) {
      const listUrl = `${baseUrl}/clients?page=${page}&limit=${limit}`;
      const emqxRes = await fetch(listUrl, {
        method: "GET",
        headers: {
          Authorization: `Basic ${basicAuth}`,
          Accept: "application/json",
        },
      });

      if (!emqxRes.ok) {
        const errBody = await emqxRes.text();
        throw new Error(`EMQX API 回應錯誤 (${emqxRes.status}): ${errBody}`);
      }

      const payload = await emqxRes.json();
      const items = Array.isArray(payload?.data) ? payload.data : [];
      allClients.push(...items);

      const hasNext = payload?.meta?.hasnext === true || items.length === limit;
      if (!hasNext || items.length === 0) break;
      page++;
    }

    return new Response(
      JSON.stringify({
        success: true,
        fetched_at: new Date().toISOString(),
        clients: allClients,
      }),
      { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } },
    );
  } catch (err) {
    return new Response(
      JSON.stringify({
        success: false,
        message: err instanceof Error ? err.message : String(err),
      }),
      { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } },
    );
  }
});
