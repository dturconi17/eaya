import { supabase } from "@/lib/supabase"

const MAX_AVATAR_BYTES = 2 * 1024 * 1024

const EXTENSIONES = new Map([
  ["image/jpeg", "jpg"],
  ["image/png", "png"],
  ["image/webp", "webp"],
])

export const uploadAvatar = async (file, userId) => {
  if (!file || typeof file.size !== "number" || file.size <= 0) {
    throw new Error("Seleccioná una imagen válida.")
  }

  const tipo = file.type
  const extension = EXTENSIONES.get(tipo)

  if (!extension) {
    throw new Error("La imagen debe ser JPG, PNG o WebP.")
  }

  if (file.size > MAX_AVATAR_BYTES) {
    throw new Error("La imagen de perfil no puede superar los 2 MB.")
  }

  const { data: { user }, error: authError } = await supabase.auth.getUser()

  if (authError || !user || user.id !== userId) {
    throw new Error("No se pudo verificar tu sesión. Volvé a iniciar sesión.")
  }

  // Mantener el formato compatible con las URLs y la política RLS de EAYA.
  // No usar el nombre ni la extensión proporcionados por el archivo.
  const filePath = `${user.id}-${Date.now()}.${extension}`

  const { error } = await supabase.storage
    .from("avatars")
    .upload(filePath, file, {
      contentType: tipo,
      upsert: false,
    })

  if (error) {
    throw error
  }

  const { data: urlData } = supabase.storage
    .from("avatars")
    .getPublicUrl(filePath)

  return urlData.publicUrl
}
