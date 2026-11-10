using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Nexus.Localization;

namespace Nexus.App;

/// Puts the window's English into the app language. The XAML and the code keep writing English, and the
/// models keep comparing English; only what is on screen changes. Text with values in it, such as
/// "Send to Anna's iPhone", is matched by its pattern ("Send to {0}") in ru.json.
static class UiText
{
    /// Elements whose text is already followed: a new English value set by the code is put into the app
    /// language right in the setter, before the frame is drawn, so English never flashes first.
    static readonly System.Runtime.CompilerServices.ConditionalWeakTable<DependencyObject, object> followed = new();

    /// Lists whose rows are already watched. A row is built from its template only when it scrolls into
    /// view, so its fixed text, such as a button's "Copy", is translated at that moment.
    static readonly System.Runtime.CompilerServices.ConditionalWeakTable<ListViewBase, object> lists = new();

    static void FollowRows(ListViewBase list)
    {
        if (lists.TryGetValue(list, out _))
        {
            return;
        }

        lists.Add(list, list);
        list.ContainerContentChanging += (_, args) =>
        {
            if (!args.InRecycleQueue && args.ItemContainer?.ContentTemplateRoot is DependencyObject row)
            {
                Translate(row);
            }
        };
    }

    static void Follow(DependencyObject node, DependencyProperty property, Action translate)
    {
        if (followed.TryGetValue(node, out var known) && known is HashSet<DependencyProperty> properties)
        {
            if (!properties.Add(property))
            {
                return;
            }
        }
        else
        {
            followed.AddOrUpdate(node, new HashSet<DependencyProperty> { property });
        }

        node.RegisterPropertyChangedCallback(property, (_, _) => translate());
    }

    /// Translates the window once when it loads. After that a followed element translates itself the moment the
    /// code sets new English. Nothing walks the window on a timer: code that builds new elements later passes
    /// them to Translate where it adds them.
    public static void Attach(FrameworkElement root)
    {
        if (!L.IsRussian)
        {
            return;
        }

        // Hidden pages too, so a page is already in the app language the first time it shows.
        Translate(root);
        root.Loaded += (_, _) => Translate(root);
    }

    public static ContentDialog Localize(ContentDialog dialog)
    {
        if (!L.IsRussian)
        {
            return dialog;
        }

        if (dialog.Title is string title)
        {
            dialog.Title = L.T(title);
        }

        if (dialog.Content is string content)
        {
            dialog.Content = L.T(content);
        }
        else if (dialog.Content is DependencyObject tree)
        {
            Walk(tree, new HashSet<DependencyObject>(ReferenceEqualityComparer.Instance));
        }

        dialog.PrimaryButtonText = L.T(dialog.PrimaryButtonText ?? "");
        dialog.SecondaryButtonText = L.T(dialog.SecondaryButtonText ?? "");
        dialog.CloseButtonText = L.T(dialog.CloseButtonText ?? "");
        dialog.Opened += (_, _) => Walk(dialog, new HashSet<DependencyObject>(ReferenceEqualityComparer.Instance));
        return dialog;
    }

    public static void Translate(DependencyObject root)
    {
        if (!L.IsRussian)
        {
            return;
        }

        Walk(root, new HashSet<DependencyObject>(ReferenceEqualityComparer.Instance));
    }

    /// Goes through the elements the code built (children, content, child) as well as the drawn tree:
    /// a hidden page or a control without its template yet is only in the first.
    static void Walk(DependencyObject node, HashSet<DependencyObject> seen)
    {
        if (!seen.Add(node))
        {
            return;
        }

        switch (node)
        {
            case TextBlock text:
                // A text with links or runs of its own keeps them.
                // A bound text keeps its binding: setting it would cut the binding off.
                if (text.GetBindingExpression(TextBlock.TextProperty) is null
                    && text.Inlines.Count <= 1 && (text.Inlines.Count == 0 || text.Inlines[0] is Run))
                {
                    Set(text.Text, value => text.Text = value);
                    Follow(text, TextBlock.TextProperty, () =>
                    {
                        if (text.GetBindingExpression(TextBlock.TextProperty) is null)
                        {
                            Set(text.Text, value => text.Text = value);
                        }
                    });
                }

                break;
            case TextBox box:
                Header(box.Header, value => box.Header = value);
                Set(box.PlaceholderText, value => box.PlaceholderText = value);
                break;
            case ComboBox combo:
                Header(combo.Header, value => combo.Header = value);
                Set(combo.PlaceholderText, value => combo.PlaceholderText = value);
                foreach (var item in combo.Items.OfType<ComboBoxItem>())
                {
                    if (item.Content is string content)
                    {
                        Set(content, value => item.Content = value);
                    }
                }

                break;
            case ToggleSwitch toggle:
                Header(toggle.Header, value => toggle.Header = value);
                Follow(toggle, ToggleSwitch.HeaderProperty, () => Header(toggle.Header, value => toggle.Header = value));
                break;
            case InfoBar bar:
                Set(bar.Title, value => bar.Title = value);
                Set(bar.Message, value => bar.Message = value);
                Follow(bar, InfoBar.TitleProperty, () => Set(bar.Title, value => bar.Title = value));
                Follow(bar, InfoBar.MessageProperty, () => Set(bar.Message, value => bar.Message = value));
                if (bar.ActionButton is ButtonBase action && action.Content is string actionText)
                {
                    Set(actionText, value => action.Content = value);
                }

                break;
            case ContentControl control when control.Content is string content:
                Set(content, value => control.Content = value);
                Follow(control, ContentControl.ContentProperty, () =>
                {
                    if (control.Content is string now)
                    {
                        Set(now, value => control.Content = value);
                    }
                });
                break;
            case SelectorBarItem selector:
                Set(selector.Text, value => selector.Text = value);
                Follow(selector, SelectorBarItem.TextProperty, () => Set(selector.Text, value => selector.Text = value));
                break;
        }

        if (node is FrameworkElement element && ToolTipService.GetToolTip(element) is string tip)
        {
            var translated = L.T(tip);
            if (!ReferenceEquals(translated, tip) && translated != tip)
            {
                ToolTipService.SetToolTip(element, translated);
            }
        }

        switch (node)
        {
            case Panel panel:
                foreach (var child in panel.Children)
                {
                    Walk(child, seen);
                }

                break;
            case Border { Child: { } child }:
                Walk(child, seen);
                break;
            case ContentControl { Content: DependencyObject content }:
                Walk(content, seen);
                break;
            case ItemsControl items:
                foreach (var item in items.Items.OfType<DependencyObject>())
                {
                    Walk(item, seen);
                }

                break;
            case InfoBar { ActionButton: { } button }:
                Walk(button, seen);
                break;
            case SelectorBar bar:
                // Its tabs are not in the drawn tree until the bar has been laid out.
                foreach (var tab in bar.Items)
                {
                    Walk(tab, seen);
                }

                break;
        }

        if (node is ListViewBase rows)
        {
            FollowRows(rows);
        }

        if (node is NavigationView navigation)
        {
            foreach (var item in navigation.MenuItems.OfType<DependencyObject>())
            {
                Walk(item, seen);
            }
        }

        var count = VisualTreeHelper.GetChildrenCount(node);
        for (var index = 0; index < count; index++)
        {
            Walk(VisualTreeHelper.GetChild(node, index), seen);
        }
    }

    static void Header(object? header, Action<object> set)
    {
        if (header is string text)
        {
            Set(text, value => set(value));
        }
    }

    static void Set(string? current, Action<string> set)
    {
        if (string.IsNullOrEmpty(current))
        {
            return;
        }

        var translated = L.T(current);
        if (translated != current)
        {
            set(translated);
        }
    }
}
