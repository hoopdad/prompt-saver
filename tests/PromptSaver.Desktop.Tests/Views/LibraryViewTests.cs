using System.Collections.Concurrent;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Documents;
using System.Windows.Input;
using PromptSaver.Application.Dtos;
using PromptSaver.Desktop.Services;
using PromptSaver.Desktop.ViewModels;
using PromptSaver.Desktop.Views;
using PromptSaver.Domain.Entities;
using PromptSaver.Domain.ValueObjects;

namespace PromptSaver.Desktop.Tests.Views;

public sealed class LibraryViewTests
{
    [Fact]
    public void LeftDoubleClickOnPromptRowOpensPrompt()
    {
        RunOnSta(() =>
        {
            (LibraryView view, LibraryViewModel viewModel, List<PromptNavigationRequest> requests) = CreateView();
            PromptSummaryDto prompt = CreateSummary();
            Run run = new("Prompt text");
            TextBlock text = new(run);
            DataGridRow row = CreateRow(prompt, text);

            MouseButtonEventArgs textArgs = RaiseDoubleClick(view.LibraryResults, MouseButton.Left, text);
            MouseButtonEventArgs runArgs = RaiseDoubleClick(view.LibraryResults, MouseButton.Left, run);

            Assert.True(textArgs.Handled);
            Assert.True(runArgs.Handled);
            Assert.Equal(2, requests.Count);
            Assert.All(requests, request =>
            {
                Assert.Equal(prompt.Id, request.PromptId);
                Assert.Equal(FocusTarget.PromptDetailHeading, request.FocusTarget);
            });
            Assert.Same(viewModel, view.DataContext);
            Assert.Same(prompt, row.Item);
        });
    }

    [Fact]
    public void DoubleClickOnActionButtonHeaderEmptySpaceOrNonLeftButtonDoesNotOpenPrompt()
    {
        RunOnSta(() =>
        {
            (LibraryView view, _, List<PromptNavigationRequest> requests) = CreateView();
            PromptSummaryDto prompt = CreateSummary();
            TextBlock buttonLabel = new() { Text = "Copy" };
            Button actionButton = new() { Content = buttonLabel };
            TextBlock rowText = new() { Text = "Prompt text" };
            StackPanel content = new();
            content.Children.Add(rowText);
            content.Children.Add(actionButton);
            DataGridRow row = CreateRow(prompt, content);
            DataGridColumnHeader header = new() { Content = "Title" };

            MouseButtonEventArgs buttonArgs = RaiseDoubleClick(view.LibraryResults, MouseButton.Left, buttonLabel);
            MouseButtonEventArgs rightClickArgs = RaiseDoubleClick(view.LibraryResults, MouseButton.Right, rowText);
            MouseButtonEventArgs headerArgs = RaiseDoubleClick(view.LibraryResults, MouseButton.Left, header);
            MouseButtonEventArgs emptyAreaArgs = RaiseDoubleClick(view.LibraryResults, MouseButton.Left, view.LibraryResults);

            Assert.False(buttonArgs.Handled);
            Assert.False(rightClickArgs.Handled);
            Assert.False(headerArgs.Handled);
            Assert.False(emptyAreaArgs.Handled);
            Assert.Empty(requests);
            Assert.Same(prompt, row.Item);
        });
    }

    private static DataGridRow CreateRow(PromptSummaryDto prompt, UIElement content)
    {
        ControlTemplate template = new(typeof(DataGridRow));
        FrameworkElementFactory presenter = new(typeof(ContentPresenter));
        presenter.SetValue(ContentPresenter.ContentSourceProperty, nameof(DataGridRow.Header));
        template.VisualTree = presenter;

        DataGridRow row = new()
        {
            Item = prompt,
            Header = content,
            Template = template,
        };
        row.Measure(new Size(400, 100));
        row.Arrange(new Rect(0, 0, 400, 100));
        return row;
    }

    private static (LibraryView View, LibraryViewModel ViewModel, List<PromptNavigationRequest> Requests) CreateView()
    {
        EnsureApplicationResources();
        LibraryViewModel viewModel = new(new NullDesktopUseCases());
        List<PromptNavigationRequest> requests = [];
        viewModel.OpenPromptRequested += (_, request) => requests.Add(request);
        LibraryView view = new()
        {
            DataContext = viewModel,
        };
        return (view, viewModel, requests);
    }

    private static MouseButtonEventArgs RaiseDoubleClick(
        DataGrid grid,
        MouseButton button,
        object source)
    {
        MouseButtonEventArgs args = new(Mouse.PrimaryDevice, 0, button)
        {
            RoutedEvent = Control.MouseDoubleClickEvent,
            Source = source,
        };
        grid.RaiseEvent(args);
        return args;
    }

    private static PromptSummaryDto CreateSummary() =>
        new(
            new PromptId(Guid.Parse("0199a59c-7c00-7000-8000-000000000060")),
            "Prompt title",
            "Prompt body",
            DateTimeOffset.UtcNow,
            null,
            0,
            new IntentSummaryDto(
                new IntentId(Guid.Parse("0199a59c-7c00-7000-8000-000000000061")),
                "Write release notes",
                false,
                null),
            IntentReviewState.Resolved,
            MetadataStatus.LocalComplete,
            0);

    private static void EnsureApplicationResources()
    {
        if (System.Windows.Application.Current is null)
        {
            App app = new();
            app.InitializeComponent();
        }
    }

    private static void RunOnSta(Action action) => StaRunner.Run(action);

    private static class StaRunner
    {
        private static readonly BlockingCollection<(Action Work, TaskCompletionSource Done)> Queue = [];

        static StaRunner()
        {
            Thread thread = new(() =>
            {
                foreach ((Action work, TaskCompletionSource done) in Queue.GetConsumingEnumerable())
                {
                    try
                    {
                        work();
                        done.SetResult();
                    }
                    catch (Exception ex)
                    {
                        done.SetException(ex);
                    }
                }
            })
            {
                IsBackground = true,
                Name = "PromptSaver.Desktop.Tests.STA",
            };
            thread.SetApartmentState(ApartmentState.STA);
            thread.Start();
        }

        public static void Run(Action action)
        {
            TaskCompletionSource done = new(TaskCreationOptions.RunContinuationsAsynchronously);
            Queue.Add((action, done));
            done.Task.GetAwaiter().GetResult();
        }
    }
}
