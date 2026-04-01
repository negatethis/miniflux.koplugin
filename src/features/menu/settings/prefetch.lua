local ButtonDialog = require('ui/widget/buttondialog')
local InputDialog = require('ui/widget/inputdialog')
local UIManager = require('ui/uimanager')
local Notification = require('shared/widgets/notification')
local EntryPaths = require('domains/utils/entry_paths')
local BatchDownloadEntriesWorkflow = require('features/browser/download/batch_download_entries_workflow')
local NetworkMgr = require('ui/network/manager')
local _ = require('gettext')
local T = require('ffi/util').template

-- **Prefetch** - Download the next N entries (from Unread or Starred) in the background.
local Prefetch = {}


---Show prefetch count configuration dialog
---@param settings MinifluxSettings Settings instance
---@param refresh_callback? function Optional callback to refresh the menu after saving
---@return nil
function Prefetch.showDialog(settings, refresh_callback)
    local current_prefetch_count = tostring(settings.prefetch_count)

    local count_dialog
    count_dialog = InputDialog:new({
        title = _('Prefetch count'),
        input = current_prefetch_count,
        input_type = 'number',
        buttons = {
            {
                {
                    text = _('Cancel'),
                    callback = function()
                        UIManager:close(count_dialog)
                    end,
                },
                {
                    text = _('Save'),
                    is_enter_default = true,
                    callback = function()
                        local new_count = tonumber(count_dialog:getInputText())
                        if new_count and new_count > 0 then
                            settings.prefetch_count = new_count
                            UIManager:close(count_dialog)
                            Notification:success(_('Prefetch saved'))
                            -- Refresh the menu to show updated limit
                            if refresh_callback then
                                refresh_callback()
                            end
                        else
                            Notification:warning(_('Please enter a valid number greater than 0'))
                        end
                    end,
                },
            },
        },
    })
    UIManager:show(count_dialog)
    count_dialog:onShowKeyboard()
end

---Get the menu item (needs plugin for entries + settings)
---@param plugin Miniflux
---@return table Menu item configuration
function Prefetch.getMenuItem(plugin)
    return {
        text_func = function()
            local n = plugin.settings.prefetch_count or 0
            if n == 0 then
                return _('Prefetch next entries (set count in submenu)')
            end
            return T(_('Prefetch next %1 entries'), n)
        end,
        help_text = _('Download next N entries from Unread or Starred list'),
        keep_menu_open = true,
        sub_item_table_func = function()
            local n = plugin.settings.prefetch_count or 0
            local items = {
                {
                    text = n == 0 and _('Prefetch count: 0 (off)') or T(_('Prefetch count: %1'), n),
                    keep_menu_open = true,
                    callback = function(touchmenu_instance)
                        Prefetch.showDialog(plugin.settings, function()
                            touchmenu_instance:updateItems()
                        end)
                    end,
                },
            }
            if n > 0 then
                table.insert(items, {
                    text = _('From Unread'),
                    keep_menu_open = true,
                    callback = function()
                        Prefetch.run(plugin, { type = 'unread' }, n)
                    end,
                })
                table.insert(items, {
                    text = _('From Starred'),
                    keep_menu_open = true,
                    callback = function()
                        Prefetch.run(plugin, { type = 'starred' }, n)
                    end,
                })
                table.insert(items, {
                    text = _('From Category'),
                    keep_menu_open = true,
                    sub_item_table_func = function()
                        local categories = plugin.categories:getCategories({
                            dialogs = {
                                loading = { text = _('Loading categories...') },
                                error = { text = _('Failed to fetch categories'), timeout = 5 }
                            }
                        })

                        local category_menu_items = {}

                        if categories then
                            for i, t in ipairs(categories) do
                                category_menu_items[i] = {
                                    text = t.title,
                                    callback = function()
                                        Prefetch.run(plugin, { type = 'categories', id = t.id }, n)
                                    end
                                }
                            end
                        end

                        return category_menu_items
                    end,
                })
            end
            return items
        end,
    }
end

---Run prefetch: fetch list, filter not-downloaded, take first N, batch download
---@param plugin Miniflux
---@param source table
---@param n number
function Prefetch.run(plugin, source, n)
    if not NetworkMgr:isOnline() then
        Notification:warning(_('Prefetch requires network'))
        return
    end
    local entries, err
    if source.type == 'categories' then
        entries, err = plugin.categories:getEntriesByCategory(source.id, {
            dialogs = { loading = { text = _('Loading entries...') } },
        })
    elseif source.type == 'unread' then
        entries, err = plugin.entries:getUnreadEntries({
            dialogs = { loading = { text = _('Loading unread...') } },
        })
    else
        local result, err2 = plugin.entries:getEntries({
            starred = true,
            order = plugin.settings.order,
            direction = plugin.settings.direction,
            limit = plugin.settings.limit,
            status = { 'unread', 'read' },
        }, {
            dialogs = { loading = { text = _('Loading starred...') } },
        })
        if err2 or not result then
            err = err2
            entries = nil
        else
            entries = result.entries or {}
        end
    end
    if err or not entries then
        Notification:warning(_('Failed to load entries'))
        return
    end
    local to_download = {}
    for _, e in ipairs(entries) do
        if not EntryPaths.isEntryDownloaded(e.id) then
            table.insert(to_download, e)
            if #to_download >= n then
                break
            end
        end
    end
    if #to_download == 0 then
        Notification:info(_('No undownloaded entries in this list'))
        return
    end
    BatchDownloadEntriesWorkflow.execute({
        entry_data_list = to_download,
        settings = plugin.settings,
        miniflux = plugin,
        completion_callback = function()
            Notification:success(T(_('Prefetched %1 entries'), #to_download))
        end,
    })
end

return Prefetch
