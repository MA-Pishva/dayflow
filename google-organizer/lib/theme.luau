--!nonstrict
-- lib/theme.luau
-- Semantic Material 3 palette tokens and layout constants bound to Noctalia theme roles.
-- Never hardcode hex values here so dark/light mode and palette switches apply automatically.

local M = {}

-- Semantic color role names resolved dynamically by Noctalia at render time.
-- Names follow the Material 3 role set used by the Stitch references.
M.colors = {
  primary = "primary",
  onPrimary = "on_primary",
  primaryContainer = "primary_container",
  onPrimaryContainer = "on_primary_container",
  primaryTint = "primary/0.16",
  primaryContainerTint = "primary_container/0.60",
  secondary = "secondary",
  onSecondary = "on_secondary",
  secondaryContainer = "secondary_container",
  onSecondaryContainer = "on_secondary_container",
  secondaryTint = "secondary/0.16",
  tertiary = "tertiary",
  tertiaryContainer = "tertiary_container",
  success = "success",
  warning = "warning",
  surface = "surface",
  onSurface = "on_surface",
  surfaceDim = "surface_dim",
  surfaceBright = "surface_bright",
  surfaceCard = "surface_container_low",
  surfacePill = "surface_container_highest",
  surfaceContainerLowest = "surface_container_lowest",
  surfaceContainerLow = "surface_container_low",
  surfaceContainer = "surface_container",
  surfaceContainerHigh = "surface_container_high",
  surfaceContainerHighest = "surface_container_highest",
  surfaceChip = "surface_container_high",
  onSurfaceVariant = "on_surface_variant",
  outline = "outline",
  border = "outline_variant",
  borderSubtle = "outline_variant/0.6",
  error = "error",
  onError = "on_error",
  errorContainer = "error_container",
  onErrorContainer = "on_error_container",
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

-- Consistent spacing tokens (Stitch: xs 4, sm 8, compact 12, md 16, lg 20).
-- md/lg stay at 12/16 so the shared 860x680 panel keeps its existing outer padding.
M.space = {
  xs = 4,
  sm = 8,
  compact = 12,
  md = 12,
  lg = 16,
  xl = 24,
}

-- Material 3 corner radii from the references.
M.radius = {
  sm = 8,
  md = 12,
  lg = 16,
  pill = 999,
}

-- Map sync state keys to semantic badge fill, text color, and glyph
function M.statusStyle(stateKey)
  if stateKey == "synced" then
    return {
      fill = M.colors.primaryContainer,
      textColor = M.colors.onPrimaryContainer,
      glyph = "check",
    }
  elseif stateKey == "syncing" then
    return {
      fill = M.colors.secondaryContainer,
      textColor = M.colors.onSecondaryContainer,
      glyph = "refresh",
    }
  elseif stateKey == "error" or stateKey == "offline" then
    return {
      fill = M.colors.errorContainer,
      textColor = M.colors.onErrorContainer,
      glyph = "alert-circle",
    }
  end

  return {
    fill = M.colors.surfaceContainerHigh,
    textColor = M.colors.onSurfaceVariant,
    glyph = "plug-connected",
  }
end

return M
