from rest_framework import viewsets, permissions, filters, status
from rest_framework.decorators import action
from rest_framework.response import Response
from django.db.models import Q
import logging

from .models import Article, Category, Tag, Comment
from .serializers import (
    ArticleListSerializer, ArticleDetailSerializer, ArticleWriteSerializer,
    CategorySerializer, TagSerializer, CommentSerializer
)

logger = logging.getLogger('news')


class IsAuthorOrReadOnly(permissions.BasePermission):
    def has_object_permission(self, request, view, obj):
        if request.method in permissions.SAFE_METHODS:
            return True
        if hasattr(obj, 'author'):
            return obj.author == request.user
        return False


class ArticleViewSet(viewsets.ModelViewSet):
    """
    CRUD API for Articles
    GET    /api/articles/           — List all published articles
    POST   /api/articles/           — Create new article (auth required)
    GET    /api/articles/{slug}/    — Article detail
    PUT    /api/articles/{slug}/    — Update article (author only)
    PATCH  /api/articles/{slug}/    — Partial update
    DELETE /api/articles/{slug}/    — Delete article (author only)
    GET    /api/articles/featured/  — Featured articles
    GET    /api/articles/breaking/  — Breaking news
    """
    queryset = Article.objects.select_related('author', 'category').prefetch_related('tags')
    permission_classes = [IsAuthorOrReadOnly]
    lookup_field = 'slug'
    filter_backends = [filters.SearchFilter, filters.OrderingFilter]
    search_fields = ['title', 'content', 'summary', 'tags__name']
    ordering_fields = ['published_at', 'views_count', 'created_at']
    ordering = ['-published_at']

    def get_queryset(self):
        qs = Article.objects.select_related('author', 'category').prefetch_related('tags')
        if self.request.user.is_authenticated:
            if self.action in ['update', 'partial_update', 'destroy']:
                return qs.filter(author=self.request.user)
        return qs.filter(status='published')

    def get_serializer_class(self):
        if self.action == 'retrieve':
            return ArticleDetailSerializer
        if self.action in ['create', 'update', 'partial_update']:
            return ArticleWriteSerializer
        return ArticleListSerializer

    def perform_create(self, serializer):
        serializer.save(author=self.request.user)
        logger.info(f'API: Article created by {self.request.user.username}')

    def retrieve(self, request, *args, **kwargs):
        instance = self.get_object()
        instance.increment_views()
        serializer = self.get_serializer(instance)
        return Response(serializer.data)

    @action(detail=False, methods=['get'])
    def featured(self, request):
        articles = Article.objects.filter(status='published', is_featured=True).order_by('-published_at')[:10]
        serializer = ArticleListSerializer(articles, many=True, context={'request': request})
        return Response(serializer.data)

    @action(detail=False, methods=['get'])
    def breaking(self, request):
        articles = Article.objects.filter(status='published', is_breaking=True).order_by('-published_at')[:10]
        serializer = ArticleListSerializer(articles, many=True, context={'request': request})
        return Response(serializer.data)

    @action(detail=False, methods=['get'])
    def popular(self, request):
        articles = Article.objects.filter(status='published').order_by('-views_count')[:10]
        serializer = ArticleListSerializer(articles, many=True, context={'request': request})
        return Response(serializer.data)

    @action(detail=False, methods=['get'], permission_classes=[permissions.IsAuthenticated])
    def my_articles(self, request):
        articles = Article.objects.filter(author=request.user).order_by('-created_at')
        serializer = ArticleListSerializer(articles, many=True, context={'request': request})
        return Response(serializer.data)


class CategoryViewSet(viewsets.ModelViewSet):
    """CRUD API for Categories"""
    queryset = Category.objects.all()
    serializer_class = CategorySerializer
    lookup_field = 'slug'
    permission_classes = [permissions.IsAuthenticatedOrReadOnly]

    @action(detail=True, methods=['get'])
    def articles(self, request, slug=None):
        category = self.get_object()
        articles = Article.objects.filter(
            status='published', category=category
        ).select_related('author').order_by('-published_at')
        serializer = ArticleListSerializer(articles, many=True, context={'request': request})
        return Response(serializer.data)


class TagViewSet(viewsets.ReadOnlyModelViewSet):
    """Read-only API for Tags"""
    queryset = Tag.objects.all()
    serializer_class = TagSerializer
    lookup_field = 'slug'

    @action(detail=True, methods=['get'])
    def articles(self, request, slug=None):
        tag = self.get_object()
        articles = Article.objects.filter(
            status='published', tags=tag
        ).select_related('author', 'category').order_by('-published_at')
        serializer = ArticleListSerializer(articles, many=True, context={'request': request})
        return Response(serializer.data)


class CommentViewSet(viewsets.ModelViewSet):
    """CRUD API for Comments"""
    queryset = Comment.objects.filter(is_approved=True).select_related('author', 'article')
    serializer_class = CommentSerializer
    permission_classes = [IsAuthorOrReadOnly, permissions.IsAuthenticatedOrReadOnly]

    def get_queryset(self):
        qs = super().get_queryset()
        article_slug = self.request.query_params.get('article')
        if article_slug:
            qs = qs.filter(article__slug=article_slug)
        return qs

    def perform_create(self, serializer):
        serializer.save(author=self.request.user)
