import { createClient } from 'npm:@supabase/supabase-js@2'

const allowedOrigin = Deno.env.get('APP_ORIGIN') ?? '*'
const corsHeaders = {
  'Access-Control-Allow-Origin': allowedOrigin,
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Content-Type': 'application/json',
}

type ChatMessage = {
  role: 'user' | 'assistant'
  content: string
}

function respond(body: Record<string, string>, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: corsHeaders })
}

Deno.serve(async (request: Request) => {
  if (request.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  if (request.method !== 'POST') return respond({ error: 'Method not allowed.' }, 405)

  const authorization = request.headers.get('Authorization')
  const accessToken = authorization?.match(/^Bearer\s+(.+)$/i)?.[1]
  if (!accessToken) return respond({ error: 'Sign in to use the AI coach.' }, 401)

  const supabaseUrl = Deno.env.get('SUPABASE_URL')
  const supabaseAnonKey = Deno.env.get('SUPABASE_ANON_KEY')
  if (!supabaseUrl || !supabaseAnonKey) {
    console.error('Supabase URL or anon key is not configured for the learning-coach function.')
    return respond({ error: 'The AI coach is not configured correctly.' }, 500)
  }

  const supabase = createClient(supabaseUrl, supabaseAnonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  })
  const { data: { user }, error: authError } = await supabase.auth.getUser(accessToken)
  if (authError || !user) return respond({ error: 'Your session is invalid or expired. Sign in again.' }, 401)

  const apiKey = Deno.env.get('OPENAI_API_KEY')
  if (!apiKey) {
    console.error('OPENAI_API_KEY is not configured for the learning-coach function.')
    return respond({ error: 'The AI coach provider is not configured. Add the OPENAI_API_KEY Supabase secret.' }, 503)
  }

  let body: { messages?: unknown }
  try {
    body = await request.json()
  } catch {
    return respond({ error: 'Request body must be valid JSON.' }, 400)
  }

  if (!Array.isArray(body.messages) || body.messages.length === 0 || body.messages.length > 12) {
    return respond({ error: 'Send between 1 and 12 conversation messages.' }, 400)
  }

  const messages: ChatMessage[] = []
  for (const message of body.messages) {
    if (
      typeof message !== 'object' || message === null ||
      !('role' in message) || !('content' in message) ||
      (message.role !== 'user' && message.role !== 'assistant') ||
      typeof message.content !== 'string' ||
      !message.content.trim() || message.content.length > 1200
    ) {
      return respond({ error: 'Each message must have a user or assistant role and contain 1–1200 characters.' }, 400)
    }
    messages.push({ role: message.role, content: message.content.trim() })
  }

  if (messages[messages.length - 1].role !== 'user') {
    return respond({ error: 'The latest conversation message must be from the user.' }, 400)
  }

  let providerResponse: Response
  try {
    providerResponse = await fetch('https://api.openai.com/v1/chat/completions', {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${apiKey}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        model: 'gpt-4o-mini',
        max_tokens: 700,
        messages: [
          {
            role: 'system',
            content: 'You are SkillQuest AI, a friendly and patient learning coach. Explain ideas clearly, use examples, ask brief follow-up questions when useful, and remember the conversation context. Help learners understand rather than simply doing graded work for them. Keep answers focused and age-appropriate.',
          },
          ...messages,
        ],
      }),
    })
  } catch (error) {
    console.error('Could not connect to the AI provider.', error)
    return respond({ error: 'The AI provider could not be reached. Please try again.' }, 502)
  }

  if (!providerResponse.ok) {
    console.error('AI provider returned an error status:', providerResponse.status)
    return respond({ error: 'The AI provider could not complete the request. Please try again later.' }, 502)
  }

  let providerBody: { choices?: { message?: { content?: unknown } }[] }
  try {
    providerBody = await providerResponse.json()
  } catch (error) {
    console.error('AI provider returned invalid JSON.', error)
    return respond({ error: 'The AI provider returned an invalid response. Please try again.' }, 502)
  }

  const reply = providerBody.choices?.[0]?.message?.content
  if (typeof reply !== 'string' || !reply.trim()) {
    console.error('AI provider response did not include a text reply.')
    return respond({ error: 'The AI provider returned an empty response. Please try again.' }, 502)
  }

  return respond({ reply: reply.trim() })
})
