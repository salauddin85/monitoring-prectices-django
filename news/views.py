from django.shortcuts import render, get_object_or_404, redirect
from django.contrib.auth.decorators import login_required
from django.contrib import messages
from django.core.paginator import Paginator
from django.db.models import Q, F
from django.http import JsonResponse
from django.views.decorators.http import require_POST
import logging

from .models import Article, Category, Tag, Comment
from .forms import ArticleForm, CommentForm, SearchForm

logger = logging.getLogger('news')


def home(request):
    """Homepage — featured, breaking and latest news"""
    featured_articles = Article.objects.filter(
        status='published', is_featured=True
    ).select_related('author', 'category').prefetch_related('tags')[:5]

    breaking_articles = Article.objects.filter(
        status='published', is_breaking=True
    ).select_related('author', 'category').order_by('-published_at')[:5]

    latest_articles = Article.objects.filter(
        status='published'
    ).select_related('author', 'category').order_by('-published_at')[:12]

    popular_articles = Article.objects.filter(
        status='published'
    ).order_by('-views_count')[:5]

    categories = Category.objects.all()

    context = {
        'featured_articles': featured_articles,
        'breaking_articles': breaking_articles,
        'latest_articles': latest_articles,
        'popular_articles': popular_articles,
        'categories': categories,
        'page_title': 'Latest News',
    }
    return render(request, 'news/home.html', context)


def article_detail(request, slug):
    """Article detail page with comments"""
    article = get_object_or_404(
        Article.objects.select_related('author', 'category').prefetch_related('tags', 'comments__author'),
        slug=slug, status='published'
    )
    article.increment_views()

    comments = article.comments.filter(is_approved=True).select_related('author')
    comment_form = CommentForm()

    related_articles = Article.objects.filter(
        status='published', category=article.category
    ).exclude(pk=article.pk).order_by('-published_at')[:4]

    if request.method == 'POST' and request.user.is_authenticated:
        comment_form = CommentForm(request.POST)
        if comment_form.is_valid():
            comment = comment_form.save(commit=False)
            comment.article = article
            comment.author = request.user
            comment.save()
            messages.success(request, 'Your comment has been posted!')
            logger.info(f'New comment on: {article.title} by {request.user.username}')
            return redirect('news:article_detail', slug=slug)

    context = {
        'article': article,
        'comments': comments,
        'comment_form': comment_form,
        'related_articles': related_articles,
        'page_title': article.title,
    }
    return render(request, 'news/article_detail.html', context)


def category_view(request, slug):
    """Articles by category"""
    category = get_object_or_404(Category, slug=slug)
    articles_list = Article.objects.filter(
        status='published', category=category
    ).select_related('author').order_by('-published_at')

    paginator = Paginator(articles_list, 9)
    page_number = request.GET.get('page')
    articles = paginator.get_page(page_number)

    context = {
        'category': category,
        'articles': articles,
        'page_title': f'Category: {category.name}',
    }
    return render(request, 'news/category.html', context)


def search_view(request):
    """Search articles"""
    form = SearchForm(request.GET)
    articles = Article.objects.none()
    query = ''

    if form.is_valid():
        query = form.cleaned_data['q']
        articles_list = Article.objects.filter(
            Q(title__icontains=query) |
            Q(content__icontains=query) |
            Q(summary__icontains=query) |
            Q(tags__name__icontains=query),
            status='published'
        ).select_related('author', 'category').distinct().order_by('-published_at')

        paginator = Paginator(articles_list, 9)
        page_number = request.GET.get('page')
        articles = paginator.get_page(page_number)
        logger.info(f'Search query: "{query}" — {articles_list.count()} results')

    context = {
        'form': form,
        'articles': articles,
        'query': query,
        'page_title': f'Search: {query}' if query else 'Search',
    }
    return render(request, 'news/search.html', context)


# ─── Article CRUD (Login Required) ───────────────────────────────────────────

@login_required
def article_create(request):
    """Create a new article"""
    if request.method == 'POST':
        form = ArticleForm(request.POST, request.FILES)
        if form.is_valid():
            article = form.save(commit=False)
            article.author = request.user
            article.save()
            form.save_m2m()
            messages.success(request, f'Article "{article.title}" created successfully!')
            logger.info(f'Article created: {article.title} by {request.user.username}')
            return redirect('news:article_detail', slug=article.slug)
    else:
        form = ArticleForm()

    context = {
        'form': form,
        'page_title': 'Create Article',
        'action': 'Create',
    }
    return render(request, 'news/article_form.html', context)


@login_required
def article_update(request, slug):
    """Update an existing article"""
    article = get_object_or_404(Article, slug=slug, author=request.user)

    if request.method == 'POST':
        form = ArticleForm(request.POST, request.FILES, instance=article)
        if form.is_valid():
            article = form.save()
            messages.success(request, f'Article "{article.title}" updated successfully!')
            logger.info(f'Article updated: {article.title} by {request.user.username}')
            return redirect('news:article_detail', slug=article.slug)
    else:
        form = ArticleForm(instance=article)

    context = {
        'form': form,
        'article': article,
        'page_title': f'Edit: {article.title}',
        'action': 'Update',
    }
    return render(request, 'news/article_form.html', context)


@login_required
def article_delete(request, slug):
    """Delete an article"""
    article = get_object_or_404(Article, slug=slug, author=request.user)

    if request.method == 'POST':
        title = article.title
        article.delete()
        messages.success(request, f'Article "{title}" deleted successfully.')
        logger.info(f'Article deleted: {title} by {request.user.username}')
        return redirect('news:my_articles')

    context = {
        'article': article,
        'page_title': f'Delete: {article.title}',
    }
    return render(request, 'news/article_confirm_delete.html', context)


@login_required
def my_articles(request):
    """List current user's articles"""
    articles_list = Article.objects.filter(
        author=request.user
    ).order_by('-created_at')

    paginator = Paginator(articles_list, 10)
    page_number = request.GET.get('page')
    articles = paginator.get_page(page_number)

    context = {
        'articles': articles,
        'page_title': 'My Articles',
        'draft_count': articles_list.filter(status='draft').count(),
        'published_count': articles_list.filter(status='published').count(),
    }
    return render(request, 'news/my_articles.html', context)


@login_required
@require_POST
def comment_delete(request, pk):
    """Delete a comment"""
    comment = get_object_or_404(Comment, pk=pk, author=request.user)
    slug = comment.article.slug
    comment.delete()
    messages.success(request, 'Comment deleted.')
    return redirect('news:article_detail', slug=slug)


def tag_view(request, slug):
    """Articles by tag"""
    tag = get_object_or_404(Tag, slug=slug)
    articles_list = Article.objects.filter(
        status='published', tags=tag
    ).select_related('author', 'category').order_by('-published_at')

    paginator = Paginator(articles_list, 9)
    articles = paginator.get_page(request.GET.get('page'))

    context = {
        'tag': tag,
        'articles': articles,
        'page_title': f'Tag: #{tag.name}',
    }
    return render(request, 'news/tag.html', context)
