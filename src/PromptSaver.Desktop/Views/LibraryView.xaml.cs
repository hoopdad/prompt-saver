using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Media3D;
using PromptSaver.Application.Dtos;
using PromptSaver.Desktop.ViewModels;

namespace PromptSaver.Desktop.Views;

public partial class LibraryView : UserControl
{
    public LibraryView()
    {
        InitializeComponent();
        Loaded += (_, _) => ApplySortDirection();
    }

    private async void OnSorting(object sender, DataGridSortingEventArgs e)
    {
        if (DataContext is not LibraryViewModel viewModel ||
            !Enum.TryParse(e.Column.SortMemberPath, out PromptSortColumn column))
        {
            return;
        }

        e.Handled = true;
        await viewModel.SortAsync(column);
        ApplySortDirection();
    }

    private void OnResultsMouseDoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton != MouseButton.Left)
        {
            return;
        }

        if (TryOpenPromptFromSource(e.OriginalSource as DependencyObject))
        {
            e.Handled = true;
        }
    }

    internal bool TryOpenPromptFromSource(DependencyObject? originalSource)
    {
        if (DataContext is not LibraryViewModel viewModel ||
            FindPromptRow(originalSource) is not DataGridRow { Item: PromptSummaryDto prompt } ||
            !viewModel.OpenPromptCommand.CanExecute(prompt))
        {
            return false;
        }

        viewModel.OpenPromptCommand.Execute(prompt);
        return true;
    }

    private static DataGridRow? FindPromptRow(DependencyObject? originalSource)
    {
        DependencyObject? current = originalSource;
        while (current is not null)
        {
            if (current is ButtonBase)
            {
                return null;
            }

            if (current is DataGridRow row)
            {
                return row;
            }

            current = GetParent(current);
        }

        return null;
    }

    private static DependencyObject? GetParent(DependencyObject child)
    {
        if (child is Visual or Visual3D)
        {
            DependencyObject? visualParent = VisualTreeHelper.GetParent(child);
            if (visualParent is not null)
            {
                return visualParent;
            }
        }

        return LogicalTreeHelper.GetParent(child);
    }

    private void ApplySortDirection()
    {
        if (DataContext is not LibraryViewModel viewModel)
        {
            return;
        }

        foreach (DataGridColumn column in LibraryResults.Columns)
        {
            column.SortDirection =
                Enum.TryParse(column.SortMemberPath, out PromptSortColumn columnKind) &&
                columnKind == viewModel.SortColumn
                    ? viewModel.SortDirection == PromptSortDirection.Ascending
                        ? ListSortDirection.Ascending
                        : ListSortDirection.Descending
                    : null;
        }
    }
}
