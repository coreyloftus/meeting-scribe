// The parts of Vercel's Node request/response this broker uses, so it needs no @vercel/node dependency.
import type { IncomingMessage, ServerResponse } from "node:http";

export interface VercelRequest extends IncomingMessage {
  query: Partial<Record<string, string | string[]>>;
  body: unknown;
}

export interface VercelResponse extends ServerResponse {
  status(code: number): this;
  json(body: unknown): this;
  send(body: unknown): this;
  redirect(status: number, url: string): this;
}
