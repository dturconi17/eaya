import "server-only";

import { requireActiveUser } from "@/lib/auth/requireActiveUser";

export async function requireActiveAdmin(req) {
  return requireActiveUser(req, ["admin"]);
}