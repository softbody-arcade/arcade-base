for _, name in ipairs({'arcadePlaytest', 'arcadePlaytestKit'}) do
  extensions.load(name)
  setExtensionUnloadMode(name, 'manual')
end
