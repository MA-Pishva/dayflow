--!nonstrict
-- lib/theme.luau
-- Semantic Material 3 palette tokens and layout constants bound to Noctalia theme roles.
-- Never hardcode hex values here so dark/light mode and palette switches apply automatically.

local M = {}

-- Semantic color role names resolved dynamically by Noctalia at render time
M.colors = {
  primary = "primary",
  onPrimary = "on_primary",
  primaryContainer = "primary_container",
  onPrimaryContainer = "on_primary_container",
  primaryTint = "primary/0.16",
  secondary = "secondary",
  onSecondary = "on_secondary",
  secondaryContainer = "secondary_container",
  onSecondaryContainer = "on_secondary_container",
  secondaryTint = "secondary/0.20",
  tertiary = "tertiary",
  tertiaryContainer = "tertiary_container",
  success = "success",
  warning = "warning",
  surface = "surface",
  onSurface = "on_surface",
  surfaceCard = "surface_container_low",
  surfacePill = "surface_container_highest",
  onSurfaceVariant = "on_surface_variant",
  border = "outline_variant",
  borderSubtle = "outline_variant/0.6",
  error = "error",
  errorTint = "error/0.16",
  notePalette = {
    "primary_container",
    "secondary_container",
    "tertiary_container",
    "surface_container_high",
    "surface_container",
  },
  avatarPalette = {
    "primary",
    "secondary",
    "tertiary",
    "error",
    "success",
    "warning",
    "surface_container_highest",
  },
}

-- Consistent spacing and corner radius tokens
M.space = {
  xs = 4,
  sm = 8,
  md = 12,
  lg = 16,
}

M.radius = {
  sm = 6,
  md = 12,
  lg = 16,
  pill = 999,
}

-- Map sync state keys to semantic badge fill, text color, and glyph
function M.statusStyle(stateKey)
  if stateKey == "synced" then
    return {
      fill = M.colors.primaryTint,
      textColor = M.colors.primary,
      glyph = "check",
    }
  elseif stateKey == "syncing" then
    return {
      fill = M.colors.secondaryTint,
      textColor = M.colors.secondary,
      glyph = "refresh",
    }
  elseif stateKey == "error" or stateKey == "offline" then
    return {
      fill = M.colors.errorTint,
      textColor = M.colors.error,
      glyph = "alert-circle",
    }
  end

  return {
    fill = M.colors.surfacePill,
    textColor = M.colors.onSurfaceVariant,
    glyph = "plug-connected",
  }
end

return M
